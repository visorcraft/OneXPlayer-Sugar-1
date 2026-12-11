#!/usr/bin/env bash
# Let Sugar Console reach the vendor sysfs nodes it needs.
#
# Sugar Console is a stock Android 14 system app. On this Android 17 image it
# is an ordinary user install, so it runs as untrusted_app and SELinux denies
# every vendor node it touches: fan speed, fan duty, battery bypass, charge
# limit, and controller status.
#
# This installs a systemless Magisk module that creates a dedicated SELinux
# type, lets untrusted apps use it, and relabels those nodes at boot.
#
# SECURITY TRADE-OFF, and it is a real one. The allow rule is on
# untrusted_app_all, not on Sugar Console, so this grants EVERY untrusted app
# on the device write access to the fan duty, battery bypass, charge limit and
# controller MCU power. Any installed app can set the fan to zero or toggle
# bypass. Narrowing it properly needs a dedicated app domain (seapp_contexts
# plus an app_domain declaration), which is a much larger change than this
# module.
#
# It is worth it only because the alternative is a stock app that cannot run
# at all, on a handheld that does nothing sensitive. REMOVE THIS MODULE once
# the Toolbox replaces Sugar Console: the Toolbox helper owns sysfs from a root
# domain and needs no SELinux rules for the app at all.
#
#   scripts/enable-sugar-console-selinux.sh --remove
#
# The relabel has to carry the app's own MLS categories. An allow rule alone
# is not enough: an mlsconstrain on file writes still denies the app, because
# the node is s0 and the app is s0:cNNN,c256,c512,c768. Reads pass without it,
# which is why a half-working setup shows fan RPM but refuses to set it.
#
# Usage:
#   scripts/enable-sugar-console-selinux.sh           install and apply now
#   scripts/enable-sugar-console-selinux.sh --check   report state, change nothing
#   scripts/enable-sugar-console-selinux.sh --remove  uninstall and relabel back

set -euo pipefail

mode=install
case "${1:-}" in
  --check) mode=check ;;
  --remove) mode=remove ;;
  -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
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

pkg=com.oxp.onexconsole
mod=sugar-console-selinux
moddir=/data/adb/modules/${mod}
type_name=sugar_console_sysfs
nodes=(
  /sys/class/hwmon/hwmon0/fan1_state
  /sys/class/hwmon/hwmon0/fan1_input
  /sys/class/onexsugar/bypass/bypass_mode
  /sys/class/onexsugar/bypass/max_capacity
  /sys/devices/platform/soc/soc:gamepad_upgrade/gamepad_status
  /sys/devices/platform/soc/soc:gamepad_upgrade/mcu_power_on
)

root="$("${ADB}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
if [[ "${root}" != *"uid=0(root)"* ]]; then
  echo "Shell is not root. Grant com.android.shell in Magisk Superuser, then run this again." >&2
  exit 1
fi

if ! "${ADB}" shell pm path "${pkg}" >/dev/null 2>&1; then
  echo "Sugar Console is not installed. Install it first, then run this again." >&2
  exit 1
fi

uid="$("${ADB}" shell "su -c 'grep \"^${pkg} \" /data/system/packages.list 2>/dev/null | cut -d\" \" -f2'" | tr -d '\r' | head -1)"
if [[ -z "${uid}" ]]; then
  uid="$("${ADB}" shell "su -c 'stat -c %u /data/data/${pkg} 2>/dev/null'" | tr -d '\r' | head -1)"
fi
if [[ ! "${uid}" =~ ^[0-9]+$ ]]; then
  echo "Could not read the uid for ${pkg}." >&2
  exit 1
fi
appid=$((uid - 10000))
cat=$((appid & 0xff))
ctx="u:object_r:${type_name}:s0:c${cat},c256,c512,c768"

rules=(
  "type ${type_name} { file_type sysfs_type }"
  "allow untrusted_app_all ${type_name} file { read write open getattr }"
)

report() {
  echo "uid ${uid} -> ${ctx}"
  echo "module ${moddir}: $("${ADB}" shell "su -c '[ -d ${moddir} ] && echo present || echo absent'" | tr -d '\r')"
  for n in "${nodes[@]}"; do
    label="$("${ADB}" shell "su -c 'ls -Z ${n} 2>/dev/null'" | tr -d '\r' | awk '{print $1}')"
    printf '  %-58s %s\n' "${n}" "${label:-<missing>}"
  done
}

case "${mode}" in
  check)
    report
    exit 0
    ;;
  remove)
    "${ADB}" shell "su -c 'rm -rf ${moddir}'"
    for n in "${nodes[@]}"; do
      "${ADB}" shell "su -c '[ -e ${n} ] && chcon u:object_r:sysfs:s0 ${n}'" >/dev/null 2>&1 || true
    done
    echo "Removed ${moddir} and relabelled the nodes back to sysfs."
    echo "Reboot to drop the policy rules."
    exit 0
    ;;
esac

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT

cat >"${workdir}/module.prop" <<EOF
id=${mod}
name=Sugar Console SELinux
version=1
versionCode=1
author=onexplayer-sugar-1
description=Let Sugar Console read and write the fan, battery bypass, and gamepad sysfs nodes.
EOF

: >"${workdir}/sepolicy.rule"
for r in "${rules[@]}"; do
  printf '%s\n' "${r}" >>"${workdir}/sepolicy.rule"
done

cat >"${workdir}/service.sh" <<EOF
#!/system/bin/sh
# Sugar Console SELinux: create the type, let untrusted apps use it, and
# relabel the vendor nodes with the app's own MLS categories.
PKG=${pkg}
NODES="${nodes[*]}"

# Magisk does not always pick up sepolicy.rule from a module, so apply the
# same statements here. Repeating them is harmless.
MP=magiskpolicy
[ -x /data/adb/magisk/magiskpolicy ] && MP=/data/adb/magisk/magiskpolicy
"\${MP}" --live 'type ${type_name} { file_type sysfs_type }' \\
  'allow untrusted_app_all ${type_name} file { read write open getattr }'

uid=\$(grep "^\${PKG} " /data/system/packages.list 2>/dev/null | cut -d' ' -f2)
[ -n "\${uid}" ] || uid=\$(stat -c %u /data/data/\${PKG} 2>/dev/null)
[ -n "\${uid}" ] || exit 0

appid=\$((uid - 10000))
cat=\$((appid & 0xff))
CTX="u:object_r:${type_name}:s0:c\${cat},c256,c512,c768"

relabel() {
  missing=0
  for n in \${NODES}; do
    if [ -e "\${n}" ]; then
      chcon "\${CTX}" "\${n}" 2>/dev/null || missing=1
    else
      missing=1
    fi
  done
  return \${missing}
}

# The onexsugar bypass driver loads well after post-fs-data, so wait for the
# nodes instead of labelling once and giving up.
i=0
while [ \${i} -lt 90 ]; do
  relabel && exit 0
  i=\$((i + 1))
  sleep 1
done
EOF

# Root writes each payload itself, into a root-owned 0700 directory. Staging
# through /data/local/tmp would leave the files at a path the shell user can
# write, and root would then copy and chmod whatever is there.
stage=/data/adb/sugar-console-selinux-stage
"${ADB}" shell "su -c 'rm -rf ${stage} && mkdir -p ${stage} && chmod 700 ${stage}'"
for f in module.prop sepolicy.rule service.sh; do
  "${ADB}" shell "su -c 'cat > ${stage}/${f}'" < "${workdir}/${f}"
done
"${ADB}" shell "su -c '
  rm -rf ${moddir} && mkdir -p ${moddir}
  cp ${stage}/module.prop ${stage}/sepolicy.rule ${stage}/service.sh ${moddir}/
  chmod 644 ${moddir}/module.prop ${moddir}/sepolicy.rule
  chmod 755 ${moddir}/service.sh
  rm -rf ${stage}
'"

# Apply the same rules now so no reboot is needed for this session.
live=""
for r in "${rules[@]}"; do
  live+=" '${r}'"
done
"${ADB}" shell "su -c \"magiskpolicy --live${live}\"" >/dev/null || true

for n in "${nodes[@]}"; do
  "${ADB}" shell "su -c '[ -e ${n} ] && chcon ${ctx} ${n}'" >/dev/null 2>&1 || true
done

report
cat <<EOF

Installed ${moddir}. The rules are live now and survive reboot.
Open Sugar Console and check the Perf tab: fan RPM should show a real number
instead of -1, and Fan manual should move the fan.

If you reinstall Sugar Console it gets a new uid, so run this again.
EOF
