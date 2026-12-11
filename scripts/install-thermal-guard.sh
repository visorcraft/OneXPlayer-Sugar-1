#!/usr/bin/env bash
# Thermal safety net for the OneXPlayer Sugar 1.
#
# Two things are missing on this image. Nothing drives the fan unless Sugar
# Console is open, so close the app and the fan sits wherever it was left. And
# nothing powers the device off if the SoC overheats: the vendor thermal engine
# ships with an empty config.
#
# This installs a systemless Magisk module running a small shell daemon that
# covers both. It writes only sysfs, never anything under /vendor, so removing
# the module is a complete undo and a bad install cannot stop the device from
# booting.
#
# Usage:
#   scripts/install-thermal-guard.sh            install and start it now
#   scripts/install-thermal-guard.sh --check    report state, change nothing
#   scripts/install-thermal-guard.sh --remove   stop it and uninstall
#   scripts/install-thermal-guard.sh --reboot   install, then reboot to confirm

set -euo pipefail

mode=install
case "${1:-}" in
  --check) mode=check ;;
  --remove) mode=remove ;;
  --reboot) mode=reboot ;;
  -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
src="${here}/thermal-guard"
mod=sugar-thermal-guard
moddir=/data/adb/modules/${mod}

root="$("${ADB}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
if [[ "${root}" != *"uid=0(root)"* ]]; then
  echo "Shell is not root. Grant com.android.shell in Magisk Superuser, then run this again." >&2
  exit 1
fi

report() {
  echo "--- ${mod} ---"
  "${ADB}" shell "su -c 'sh'" 2>&1 <<EOF | tr -d '\r'
    if [ -d ${moddir} ]; then
      # A pid from the file is only the guard if the process is. The file
      # survives reboots and the number is reused; kill -0 on the number once
      # reported an unrelated vendor daemon as a running guard.
      pid=\$(cat ${moddir}/guard.pid 2>/dev/null)
      running=""
      c=\$(tr "\0" " " 2>/dev/null < /proc/\${pid:-0}/cmdline)
      case "\$c" in
        *"sh ${moddir}/guard.sh ") running=yes ;;
      esac
      if [ -n "\$running" ]; then
        echo "daemon   running (pid \$pid)"
      else
        echo "daemon   NOT running"
      fi
      ${moddir}/guard.sh --status 2>/dev/null | sed "s/^/status   /"
      echo "log      \$(tail -n 1 ${moddir}/guard.log 2>/dev/null)"
    else
      echo "module   not installed"
    fi
EOF
}

case "${mode}" in
  check)
    report
    exit 0
    ;;
  remove)
    "${ADB}" shell "su -c '
      # Stop the guard, and only the guard: the pid file can name a process
      # that reused the number after a reboot.
      pid=\$(cat ${moddir}/guard.pid 2>/dev/null)
      c=\$(tr \"\\0\" \" \" 2>/dev/null < /proc/\${pid:-0}/cmdline)
      case \"\$c\" in
        *\"sh ${moddir}/guard.sh \") kill \"\$pid\" 2>/dev/null ;;
      esac
      rm -f ${moddir}/guard.pid
      if [ -f ${moddir}/cpufreq.baseline ]; then
        # The baseline is \"<policy> <maximum> <minimum>\", or the two fields
        # v1.1 wrote. The cap goes first: a minimum above it would be rejected.
        while read -r p hi lo; do
          [ -n \"\$p\" ] && echo \"\$hi\" > \"\$p/scaling_max_freq\" 2>/dev/null
          [ -n \"\$lo\" ] || continue
          case \"\$lo\" in *[!0-9]*) continue ;; esac
          case \"\$hi\" in *[!0-9]*) continue ;; esac
          [ \"\$lo\" -le \"\$hi\" ] && echo \"\$lo\" > \"\$p/scaling_min_freq\" 2>/dev/null
        done < ${moddir}/cpufreq.baseline
      fi
      fan=/sys/class/hwmon/hwmon0/fan1_state
      for h in /sys/class/hwmon/hwmon*; do
        read -r name <\"\$h/name\" 2>/dev/null || continue
        [ \"\$name\" = pwmfan ] || continue
        [ -f \"\$h/fan1_state\" ] || continue
        fan=\"\$h/fan1_state\"
        break
      done
      echo 0 > \"\$fan\" 2>/dev/null
      rm -rf ${moddir}
    '" >/dev/null 2>&1 || true
    echo "Removed ${moddir}, restored cpufreq limits, fan back to firmware control."
    echo "Reboot to be certain nothing is left running."
    exit 0
    ;;
esac

for f in module.prop guard.sh service.sh uninstall.sh; do
  [[ -f "${src}/${f}" ]] || { echo "Missing ${src}/${f}" >&2; exit 1; }
done

# Root creates every payload itself, into a root-owned 0700 directory. Staging
# through /data/local/tmp would leave the files at a path the shell user can
# write, and root then copies and chmods whatever is there.
stage=/data/adb/sugar-thermal-guard-stage
"${ADB}" shell "su -c 'rm -rf ${stage} && mkdir -p ${stage} && chmod 700 ${stage}'"
for f in module.prop guard.sh service.sh uninstall.sh; do
  "${ADB}" shell "su -c 'cat > ${stage}/${f}'" < "${src}/${f}"
done
"${ADB}" shell "su -c 'chmod 644 ${stage}/module.prop && chmod 755 ${stage}/guard.sh ${stage}/service.sh ${stage}/uninstall.sh'"

# Prove the thresholds before anything is allowed to hold the power button.
# The self-test leaves the fan and the cpufreq limits alone, so it is safe on
# a hot device.
selftest_out=""
if selftest_out="$("${ADB}" shell "su -c '/system/bin/sh -n ${stage}/guard.sh && ${stage}/guard.sh --selftest'" 2>&1 | tr -d '\r')" &&
   grep -q "selftest passed" <<< "${selftest_out}"; then
  selftest_ok=1
else
  selftest_ok=0
fi
printf '%s\n' "${selftest_out}" >&2
if [[ "${selftest_ok}" -ne 1 ]]; then
  echo "Self-test failed. Nothing was installed." >&2
  "${ADB}" shell "su -c 'rm -rf ${stage}'" >/dev/null 2>&1 || true
  exit 1
fi

"${ADB}" shell "su -c '
  # Stop the old daemon first: replacing the directory under a running one
  # would leave two daemons writing the same fan node. Only the daemon is
  # signalled: the pid file can name a process that reused the number after
  # a reboot.
  pid=\$(cat ${moddir}/guard.pid 2>/dev/null)
  c=\$(tr \"\\0\" \" \" 2>/dev/null < /proc/\${pid:-0}/cmdline)
  case \"\$c\" in
    *\"sh ${moddir}/guard.sh \") kill \"\$pid\" 2>/dev/null ;;
  esac
  rm -f ${moddir}/guard.pid
  # A guard stopped in the middle of a clamp leaves the caps pinned. Put them
  # back from its baseline before starting the replacement.
  if [ -f ${moddir}/cpufreq.saved ] && [ -f ${moddir}/cpufreq.baseline ]; then
    # The baseline is \"<policy> <maximum> <minimum>\", or the two fields v1.1
    # wrote. The cap goes first: a minimum above it would be rejected.
    while read -r p hi lo; do
      [ -n \"\$p\" ] && echo \"\$hi\" > \"\$p/scaling_max_freq\" 2>/dev/null
      [ -n \"\$lo\" ] || continue
      case \"\$lo\" in *[!0-9]*) continue ;; esac
      case \"\$hi\" in *[!0-9]*) continue ;; esac
      [ \"\$lo\" -le \"\$hi\" ] && echo \"\$lo\" > \"\$p/scaling_min_freq\" 2>/dev/null
    done <${moddir}/cpufreq.baseline
    rm -f ${moddir}/cpufreq.saved
  fi
  mkdir -p ${moddir}
  cp ${stage}/module.prop ${stage}/guard.sh ${stage}/service.sh ${stage}/uninstall.sh ${moddir}/
  chmod 644 ${moddir}/module.prop
  chmod 755 ${moddir}/guard.sh ${moddir}/service.sh ${moddir}/uninstall.sh
  rm -rf ${stage}
'" >/dev/null

# Start it now rather than waiting for a reboot, so the device is covered the
# moment this script returns.
"${ADB}" shell "su -c 'setsid ${moddir}/guard.sh </dev/null >/dev/null 2>&1 &'" >/dev/null 2>&1 || true
sleep 3

report
cat <<EOF

Installed ${moddir} and started it. The fan is under guard control now.

It survives reboot on its own. Reboot when you are at the device, and if it
does not come back, hold volume-down during boot for Magisk safe mode.

Check on it any time with:
  scripts/install-thermal-guard.sh --check
EOF

if [[ "${mode}" == "reboot" ]]; then
  echo
  echo "Rebooting in 5 seconds. Hold volume-down if it does not come back."
  sleep 5
  "${ADB}" reboot
fi
