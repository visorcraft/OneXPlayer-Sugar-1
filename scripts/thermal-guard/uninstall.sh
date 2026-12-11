#!/system/bin/sh
# Magisk runs this when the module is removed. Undo the two things the guard
# changes that would otherwise stick: the fan duty and the cpufreq clamp.
MOD=/data/adb/modules/sugar-thermal-guard

# Stop the guard, and only the guard. The pid file survives reboots and the
# number is reused, so signalling whatever holds it now could kill a process
# that has nothing to do with this module. The process has to be the daemon:
# this script, run by a shell, with nothing after its path on the command
# line. An editor or a pager that has the file open does not qualify.
if [ -f "$MOD/guard.pid" ]; then
  read -r p <"$MOD/guard.pid" 2>/dev/null
  case "$p" in '' | *[!0-9]*) p="" ;; esac
  c="$(tr "\0" " " 2>/dev/null <"/proc/${p:-0}/cmdline")"
  case "$c" in
    *sh" $MOD/guard.sh ") kill "$p" 2>/dev/null ;;
  esac
  rm -f "$MOD/guard.pid"
fi

# The baseline is "<policy> <maximum> <minimum>", or the two fields v1.1
# wrote. The cap goes first: a clamp lowers the minimum to the hardware
# floor and nothing raises it again, and a minimum above the cap just
# written would be rejected by the kernel.
if [ -f "$MOD/cpufreq.baseline" ]; then
  while read -r p hi lo; do
    [ -n "$p" ] && echo "$hi" >"$p/scaling_max_freq" 2>/dev/null
    case "$lo" in '' | *[!0-9]*) continue ;; esac
    case "$hi" in '' | *[!0-9]*) continue ;; esac
    [ "$lo" -le "$hi" ] && echo "$lo" >"$p/scaling_min_freq" 2>/dev/null
  done <"$MOD/cpufreq.baseline"
fi
