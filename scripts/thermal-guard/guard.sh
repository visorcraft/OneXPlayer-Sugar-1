#!/system/bin/sh
# Sugar 1 thermal guard.
#
# The stock fan controller only runs while Sugar Console is open. Close the app
# and nothing writes the fan; on this image nothing powers the device off if it
# overheats either. This daemon covers both gaps.
#
# Bands, on the hottest of the CPU and GPU thermal zones:
#   110 C  power off
#   103 C  pin every cpufreq policy to its hardware floor, fan to full
#    80 C  fan to full
#   below  fan follows a curve, unless a fan controller app is already running
#
# SG8350P per-core hotspots sit at 94-97 C under normal full-speed benchmarks
# with 99% fans. Qualcomm thermal-pause is 108 C and VIRTUAL-*-SHUTDOWN is
# 115 C, so the poweroff band remains 5 C below Qualcomm's and 35 C below the
# PMIC's 145 C critical threshold.
#
# The two upper bands have to hold for three consecutive samples before they
# act, and neither acts at all during the first 30 seconds after start. Both
# exist for the same reason: sensors report garbage while the kernel is still
# bringing them up, and one bad read must never be able to power the device
# off. Observed on this device: a single 95 C+ sample 19 seconds into a boot.
#
# Nothing under /vendor is written, so removing the module is a clean undo.
#
# This runs under Android's mksh, where two kinds of shell error end the
# daemon on the spot: an arithmetic error, and a redirection that fails on a
# special builtin such as ":" or "exec". So numbers are checked before they
# reach arithmetic, helpers never reuse a variable the main loop owns, empty
# files are created with printf rather than ":", and the daemon's stderr goes
# to its log.
#
# ponytail: shell, not a compiled daemon. 27 file reads a second is nothing,
# and a daemon that can be read top to bottom is one that can be trusted with
# the power button.

MOD=/data/adb/modules/sugar-thermal-guard
HWMON_ROOT=/sys/class/hwmon
FAN=$HWMON_ROOT/hwmon0/fan1_state
LOG=$MOD/guard.log
SAVE=$MOD/cpufreq.saved
BASELINE=$MOD/cpufreq.baseline
RESTORE=/data/adb/sugar-toolbox/cpufreq.restore
CPUFREQ_ROOT=/sys/devices/system/cpu/cpufreq
PIDFILE=$MOD/guard.pid
# This script's own path, as the daemon's command line carries it. A variable
# only so the self-test can point the lookup at a stand-in.
guard_script=$0
POLL=1
GRACE=30
DEBOUNCE=3

# The toolbox helper publishes a heartbeat counter at this path. The guard
# yields the fan to it only while that counter keeps advancing; this many
# consecutive unchanged polls means the helper is gone and the fan is ours
# again. At POLL=1 that is about five seconds.
HELPER_BEAT=/data/adb/sugar-toolbox/heartbeat
HELPER_STALL_POLLS=5

# Apps that drive the fan themselves. While one is alive the guard keeps its
# hands off below 80 C, so the two never fight over the same node.
CONTROLLERS="com.oxp.onexconsole"

log() {
  echo "$(date +%H:%M:%S) $*" >>"$LOG" 2>/dev/null
}

# Zones are matched by type, never by number: the numbering shifts between
# kernels, the names do not. This picks up cpuss-*, cpu-<n>-*, gpuss-*, which
# is 27 zones on this device and skips the bogus ones (camera, pm8550, wlan).
resolve_zones() {
  ZONES=""
  for z in /sys/class/thermal/thermal_zone*; do
    read -r t <"$z/type" 2>/dev/null || continue
    case "$t" in
      cpuss-* | cpu-[0-9]* | gpuss-*) ZONES="$ZONES $z" ;;
    esac
  done
}

# Fan controllers are matched by name for the same reason as thermal zones.
# Every variable carries the "rf_" prefix: a shell function has no locals.
resolve_fan() {
  FAN="$HWMON_ROOT/hwmon0/fan1_state"
  for rf_h in "$HWMON_ROOT"/hwmon*; do
    read -r rf_name <"$rf_h/name" 2>/dev/null || continue
    [ "$rf_name" = pwmfan ] || continue
    [ -f "$rf_h/fan1_state" ] || continue
    FAN="$rf_h/fan1_state"
    break
  done
}

# Leaves the hottest sane reading in $hottest, millidegrees, and the number
# of zones that gave one in $valid.
#
# A sensor that is absent or faulted reports 0 or a large negative, and a real
# die never reads past 150 C, so both ends are dropped.
#
# $valid matters: a cold reading and a dead sensor both leave $hottest at 0,
# and the caller has to be able to tell them apart. Without it, every sensor
# failing would look like a cold device and the fan would be driven to its
# minimum instead of its maximum.
read_temp() {
  hottest=0
  valid=0
  for z in $ZONES; do
    read -r v <"$z/temp" 2>/dev/null || continue
    case "$v" in '' | *[!0-9-]*) continue ;; esac
    [ "$v" -le 1000 ] && continue
    [ "$v" -ge 150000 ] && continue
    [ "$v" -gt "$hottest" ] && hottest=$v
    valid=$((valid + 1))
  done
}

set_fan() {
  echo "$1" >"$FAN" 2>/dev/null
}

# $1 = millidegrees, leaves the duty percentage in $duty.
curve() {
  t=$(($1 / 1000))
  if [ "$t" -ge 80 ]; then duty=99
  elif [ "$t" -ge 70 ]; then duty=80
  elif [ "$t" -ge 60 ]; then duty=65
  elif [ "$t" -ge 50 ]; then duty=50
  elif [ "$t" -ge 40 ]; then duty=35
  else duty=20
  fi
}

# Thresholds, with no side effects.
# $1 = millidegrees. Leaves $duty, $clamp and $poweroff.
decide() {
  if [ "$1" -ge 110000 ]; then
    duty=99; clamp=1; poweroff=1
  elif [ "$1" -ge 103000 ]; then
    duty=99; clamp=1; poweroff=0
  elif [ "$1" -ge 80000 ]; then
    duty=99; clamp=0; poweroff=0
  else
    clamp=0; poweroff=0
    curve "$1"
  fi
}

# One sample through the debounce. Still no side effects, so the same code
# path the daemon runs is the one the self-test runs.
#
# $1 = millidegrees, $2 = grace samples remaining.
# Reads and writes $hot, $over, $clamped. Leaves $do_clamp, $do_release,
# $do_poweroff and $duty.
#
# The release is decided on what the temperature alone asks for. The grace
# period stops the upper bands from acting on a reading that may be garbage,
# but it must not unpin a clamp that is already in effect: on a hot device
# that would lift it for the whole grace period.
step() {
  decide "$1"
  clamp_wanted=$clamp
  if [ "$2" -gt 0 ]; then
    clamp=0
    poweroff=0
  fi

  if [ "$clamp" -eq 1 ]; then hot=$((hot + 1)); else hot=0; fi
  if [ "$poweroff" -eq 1 ]; then over=$((over + 1)); else over=0; fi

  do_clamp=0
  do_release=0
  do_poweroff=0
  [ "$hot" -ge "$DEBOUNCE" ] && [ "$clamped" -eq 0 ] && do_clamp=1
  [ "$clamp_wanted" -eq 0 ] && [ "$clamped" -eq 1 ] && do_release=1
  [ "$over" -ge "$DEBOUNCE" ] && do_poweroff=1
}

# Pins each policy to its hardware floor: writes cpuinfo_min_freq into the
# minimum and into the maximum. No bookkeeping and no log, so the main loop
# can call it on every poll while a clamp is wanted.
#
# The floor, not the minimum as it stands. Android briefly raises a
# cluster's minimum during a frequency boost, measured on this device even
# at idle at about one sample in 48. Pinning to a boosted minimum lowered
# nothing, did nothing on later polls while the boost held, and could raise
# a policy that had been clamped correctly a moment earlier.
#
# The minimum is written as well as the maximum. The kernel lowers the
# minimum by itself when a cap lands below it; writing it makes the clamp
# the same on a policy that does not, and it can only ever lower, because
# the floor is the lowest frequency the policy has.
#
# With no cpuinfo_min_freq to read, the policy is pinned to its minimum as
# v1.1 did. Skipping it would leave that policy uncapped, which is worse
# than pinning to a value that may be a boost.
#
# Every variable carries the "pin_" prefix: a shell function has no locals.
pin_cpu() {
  for pin_p in "$CPUFREQ_ROOT"/policy*; do
    read -r pin_floor 2>/dev/null <"$pin_p/cpuinfo_min_freq" || pin_floor=""
    case "$pin_floor" in '' | *[!0-9]*) pin_floor="" ;; esac
    [ -n "$pin_floor" ] && [ "$pin_floor" -le 0 ] && pin_floor=""
    if [ -z "$pin_floor" ]; then
      read -r pin_floor 2>/dev/null <"$pin_p/scaling_min_freq" || continue
    fi
    echo "$pin_floor" >"$pin_p/scaling_min_freq" 2>/dev/null
    echo "$pin_floor" >"$pin_p/scaling_max_freq" 2>/dev/null
  done
}

clamp_cpu() {
  [ -f "$SAVE" ] && return
  printf "" >"$SAVE" 2>/dev/null
  pin_cpu
  log "clamped cpufreq to the hardware floor"
}

# Works out the cap one policy should be under once nothing is clamping
# it: the published mode, else the baseline, else the hardware maximum.
# Sets $rel_want to it, $rel_source to where it came from, and $rel_floor to
# the minimum to put back beside it, "" when there is none. Writes nothing.
#
# $1 = policy name. $2 = a file of "policy=value" lines: the mode the toolbox
# helper published. $3 = a file of "directory value [minimum]" lines: the
# baseline. Either may be "-" for none.
#
# The first file that names the policy with a usable number wins: for the mode
# that is a whole number of kHz no lower than the policy's own minimum; for the
# baseline it also has to be above that minimum, because the minimum is what a
# baseline holds when it was captured with the policies pinned. A number above
# the hardware maximum is brought down to it rather than handed to the kernel
# to reject. With nothing usable the policy goes to that maximum, which is
# what an uncapped CPU looks like.
#
# The baseline is read even when the mode file named the policy, because it
# carries the minimum to put back and the mode file has no opinion about that.
# A line whose maximum is not above the minimum recorded beside it was taken
# while the policy was pinned or in the middle of a boost, so neither number
# on it is believed. A two-field line is what v1.1 wrote: it restores the
# maximum and leaves the minimum alone.
#
# Every policy whose limits can be read is released to something. A file that
# is empty, cut off or written for another set of policies must not leave a
# policy on the clamp minimum, where nothing would ever raise it again before
# a reboot.
#
# Leaves $rel_source as "mode", "baseline" or "maximum", or "" if this
# policy's limits could not be read at all, in which case it is left
# untouched. Every variable carries the "rel_" prefix: a shell function has no
# locals, and the main loop counts its polls in $n.
release_target() {
  rel_source=""
  rel_want=""
  rel_floor=""
  rel_base=""
  read -r rel_lo 2>/dev/null <"$CPUFREQ_ROOT/$1/scaling_min_freq" || rel_lo=""
  read -r rel_cap 2>/dev/null <"$CPUFREQ_ROOT/$1/cpuinfo_max_freq" || rel_cap=""
  case "$rel_lo" in '' | *[!0-9]*) return 0 ;; esac
  case "$rel_cap" in '' | *[!0-9]*) return 0 ;; esac
  [ "$rel_lo" -gt 0 ] && [ "$rel_cap" -gt 0 ] || return 0

  if [ "$2" != "-" ] && [ -f "$2" ]; then
    while IFS='=' read -r rel_name rel_value; do
      if [ "$rel_name" = "$1" ]; then
        case "$rel_value" in '' | *[!0-9]*) rel_value="" ;; esac
        if [ -n "$rel_value" ] && [ "$rel_value" -ge "$rel_lo" ]; then
          rel_want=$rel_value
          rel_source=mode
        fi
        break
      fi
    done <"$2"
  fi

  if [ "$3" != "-" ] && [ -f "$3" ]; then
    while read -r rel_name rel_value rel_min; do
      if [ "${rel_name##*/}" = "$1" ]; then
        case "$rel_value" in '' | *[!0-9]*) rel_value="" ;; esac
        case "$rel_min" in '' | *[!0-9]*) rel_min="" ;; esac
        if [ -n "$rel_value" ] && [ -n "$rel_min" ] && [ "$rel_value" -le "$rel_min" ]; then
          rel_value=""
          rel_min=""
        fi
        if [ -n "$rel_value" ] && [ "$rel_value" -gt "$rel_lo" ]; then
          rel_base=$rel_value
          rel_floor=$rel_min
        fi
        break
      fi
    done <"$3"
  fi

  if [ -z "$rel_want" ] && [ -n "$rel_base" ]; then
    rel_want=$rel_base
    rel_source=baseline
  fi

  if [ -z "$rel_want" ]; then
    rel_want=$rel_cap
    rel_source=maximum
  elif [ "$rel_want" -gt "$rel_cap" ]; then
    rel_want=$rel_cap
  fi
}

# Writes one policy's target. See release_target. Leaves $rel_min_done at 1
# when the minimum went back as well, 0 when it was left alone.
#
# The cap goes first. The clamp lowered the minimum to the hardware floor and
# nothing raises it again, so the release puts back the minimum captured at
# start; a minimum above the cap just written would be rejected by the
# kernel, so that one is left where the clamp put it.
release_policy() {
  rel_min_done=0
  release_target "$1" "$2" "$3"
  [ -n "$rel_source" ] || return 0
  echo "$rel_want" >"$CPUFREQ_ROOT/$1/scaling_max_freq" 2>/dev/null
  if [ -n "$rel_floor" ] && [ "$rel_floor" -le "$rel_want" ]; then
    echo "$rel_floor" >"$CPUFREQ_ROOT/$1/scaling_min_freq" 2>/dev/null
    rel_min_done=1
  fi
}

# The log line says where each policy went, so a mode file that no longer
# matches this device shows up as policies released to the baseline or to the
# maximum instead of to the mode, and a policy that could not be touched shows
# up too. A minimum that could not go back is counted on the line before it,
# so the tally stays the last line of a release.
release_cpu() {
  # Deliberately no check for the clamp marker. The caller releases when it
  # holds the clamp in memory, and a marker that could not be written must
  # not leave the policies pinned with nothing to release them.
  rel_mode=0
  rel_baseline=0
  rel_maximum=0
  rel_untouched=0
  rel_min_left=0
  for rel_p in "$CPUFREQ_ROOT"/policy*; do
    release_policy "${rel_p##*/}" "${RESTORE:--}" "${BASELINE:--}"
    case "$rel_source" in
      mode) rel_mode=$((rel_mode + 1)) ;;
      baseline) rel_baseline=$((rel_baseline + 1)) ;;
      maximum) rel_maximum=$((rel_maximum + 1)) ;;
      *) rel_untouched=$((rel_untouched + 1)) ;;
    esac
    if [ -n "$rel_source" ] && [ "$rel_min_done" -eq 0 ]; then
      rel_min_left=$((rel_min_left + 1))
    fi
  done
  rm -f "$SAVE"
  if [ "$rel_min_left" -gt 0 ]; then
    log "minimums not restored: $rel_min_left (no baseline minimum, or above the restored cap)"
  fi
  log "released cpufreq clamp: mode=$rel_mode baseline=$rel_baseline maximum=$rel_maximum untouched=$rel_untouched"
}

# Captured at start, then refreshed every tenth poll while unclamped until all
# policies have resting minimums. Early boot can temporarily hold
# scaling_min_freq at scaling_max_freq; saving that as the final baseline would
# make release_target reject the minimums.
#
# Saving scaling_max_freq at clamp time is wrong: the kernel's own passive
# trip at 95 C has already lowered it by then, so releasing restores the
# throttled value and the cap becomes permanent. Observed on this device:
# policy7 sat at 3244800 after one event instead of its 3302400, and never
# recovered. A start that finds the policies pinned therefore keeps the
# baseline already on disk instead of capturing the clamp.
#
# The minimum is written on the same line, third, for the same reason and
# with the same rule: a clamp lowers the minimum to the hardware floor and
# nothing raises it again, so a release has to put back what the system had,
# and at clamp time that reading may be a boost rather than the resting
# minimum. A line with no third field is what v1.1 wrote and restores the
# maximum alone.
#
# Every variable carries the "bhvm_" prefix: a shell function has no locals.
baseline_has_valid_mins() {
  [ -f "$BASELINE" ] || return 1
  bhvm_valid=0
  while read -r bhvm_name bhvm_max bhvm_min bhvm_extra; do
    [ -n "$bhvm_name$bhvm_max$bhvm_min$bhvm_extra" ] || continue
    [ -z "$bhvm_extra" ] || return 1
    case "$bhvm_max" in '' | *[!0-9]*) return 1 ;; esac
    case "$bhvm_min" in '' | *[!0-9]*) return 1 ;; esac
    [ "$bhvm_max" -gt "$bhvm_min" ] || return 1
    bhvm_valid=1
  done <"$BASELINE"
  [ "$bhvm_valid" -eq 1 ]
}

# Every variable carries the "base_" prefix: a shell function has no locals.
save_baseline() {
  base_resting=1
  for base_p in "$CPUFREQ_ROOT"/policy*; do
    read -r base_hi 2>/dev/null <"$base_p/scaling_max_freq" || { base_resting=0; continue; }
    read -r base_lo 2>/dev/null <"$base_p/scaling_min_freq" || { base_resting=0; continue; }
    case "$base_hi" in '' | *[!0-9]*) base_resting=0; continue ;; esac
    case "$base_lo" in '' | *[!0-9]*) base_resting=0; continue ;; esac
    [ "$base_hi" -gt "$base_lo" ] || base_resting=0
  done

  if [ "$base_resting" -eq 1 ]; then
    base_write=1
    baseline_ready=1
  else
    baseline_ready=0
    base_write=0
    baseline_has_valid_mins || base_write=1
  fi

  [ "$base_write" -eq 1 ] || return 0
  printf "" >"$BASELINE" 2>/dev/null
  for base_p in "$CPUFREQ_ROOT"/policy*; do
    read -r base_hi 2>/dev/null <"$base_p/scaling_max_freq" || continue
    read -r base_lo 2>/dev/null <"$base_p/scaling_min_freq" || base_lo=""
    case "$base_lo" in '' | *[!0-9]*) base_lo="" ;; esac
    if [ -n "$base_lo" ]; then
      echo "$base_p $base_hi $base_lo" >>"$BASELINE"
    else
      echo "$base_p $base_hi" >>"$BASELINE"
    fi
  done
}

controller_running() {
  for c in $CONTROLLERS; do
    pidof "$c" >/dev/null 2>&1 && return 0
  done
  return 1
}

# Is the toolbox helper alive?
#
# $1 = heartbeat value read this poll ("" when the file is absent or empty)
# $2 = value seen on the previous poll
# Reads and writes $helper_stall. Leaves $helper_owns.
#
# No forks and no fan writes, so the self-test can drive it. A counter that
# has not moved since the last poll counts as stalled. A missing or
# non-numeric counter is not a slow helper but no helper: nothing is writing
# that file, so the fan is the guard's on this poll rather than in five
# seconds' time, and the log does not say a controller took over when there
# is none.
helper_liveness() {
  case "$1" in
    '' | *[!0-9]*)
      helper_stall=$HELPER_STALL_POLLS
      ;;
    *)
      if [ "$1" = "$2" ]; then
        helper_stall=$((helper_stall + 1))
      else
        helper_stall=0
      fi
      ;;
  esac

  if [ "$helper_stall" -ge "$HELPER_STALL_POLLS" ]; then
    helper_owns=0
  else
    helper_owns=1
  fi
}

# Is $1 the daemon: a copy of the script at $2, run by a shell, with no
# arguments? Leaves $guard_pid set to $1 when it is, empty otherwise.
#
# The path is a parameter, not a constant, so the self-test can prove both
# answers with a stand-in script while the file sits wherever the installer
# staged it. Nothing after the path is accepted, so a status or test run of
# this same script is never mistaken for the daemon, and the interpreter in
# front of it has to end in "sh", so an editor or a pager that merely has the
# file open is not either.
#
# The variables here carry a prefix on purpose. A shell function has no
# locals, and the main loop counts its polls in $n: a helper that reused that
# name would corrupt the loop, and under this shell an arithmetic error kills
# the daemon.
is_guard() {
  guard_pid=""
  case "$1" in '' | *[!0-9]*) return 0 ;; esac
  is_c="$(tr "\0" " " 2>/dev/null <"/proc/${1}/cmdline")"
  case "$is_c" in
    *sh" $2 ") guard_pid=$1 ;;
  esac
}

# The pid file survives reboots and pids are reused, so a live pid proves
# nothing about what is running. Leaves $guard_pid set only when the process
# named in the pid file is the daemon.
find_guard() {
  guard_pid=""
  [ -f "$PIDFILE" ] || return 0
  read -r find_p 2>/dev/null <"$PIDFILE" || return 0
  is_guard "$find_p" "$guard_script"
}

# Is a clamp in effect?
#
# The guard's clamp leaves a policy with its maximum on its minimum, on the
# hardware floor, and strictly below the cap it should be under. A maximum
# sitting on the minimum anywhere above the floor is something else and must
# not count: this image briefly raises a cluster's minimum frequency during
# boosts, observed even at idle, and a start that mistook one of those for a
# clamp would log a clamp that never happened and keep the baseline from
# being captured.
#
# A policy pinned by v1.1, which pinned to the minimum as it stood rather
# than to the floor, is not recognised either: it cannot be told from a
# boost. The installer puts the caps back before it replaces the module, and
# a guard that starts over such a clamp captures a baseline it will not
# believe rather than resuming one it cannot identify.
caps_pinned() {
  for pin_p in "$CPUFREQ_ROOT"/policy*; do
    read -r pin_lo 2>/dev/null <"$pin_p/scaling_min_freq" || continue
    read -r pin_hi 2>/dev/null <"$pin_p/scaling_max_freq" || continue
    case "$pin_lo$pin_hi" in '' | *[!0-9]*) continue ;; esac
    [ "$pin_hi" -le "$pin_lo" ] || continue
    read -r pin_floor 2>/dev/null <"$pin_p/cpuinfo_min_freq" || pin_floor=""
    case "$pin_floor" in '' | *[!0-9]*) pin_floor="" ;; esac
    if [ -n "$pin_floor" ]; then
      [ "$pin_hi" -le "$pin_floor" ] || continue
    fi
    release_target "${pin_p##*/}" "${RESTORE:--}" "${BASELINE:--}"
    [ -n "$rel_source" ] || continue
    [ "$pin_hi" -lt "$rel_want" ] && return 0
  done
  return 1
}

resolve_zones
resolve_fan

if [ "${1:-}" = "--status" ]; then
  read_temp
  read -r fan <"$FAN" 2>/dev/null || fan=unknown
  echo "zones=$(echo $ZONES | wc -w) hottest=$hottest fan=$fan clamped=$([ -f "$SAVE" ] && echo yes || echo no)"
  exit 0
fi

# The clamp, the release and the start-time clamp check against a fake cpufreq
# tree. Run it by hand; it writes only under /tmp.
#
# A clamp releases to the mode the toolbox helper published when that file
# names the policy with a usable number. Anything else falls back, first to
# the baseline and then to the hardware maximum. The cases below are the ways
# a real file can be wrong, and in every one both policies have to come off
# the clamp minimum: a policy left there stays slow until a reboot. Every
# release is checked for the minimum it puts back as well, and pin_cpu is
# driven against the same tree with a boost standing in for the one this
# image raises by itself.
#
# Every case also checks that the release leaves the main loop's own
# variables alone, and then runs the arithmetic the loop performs on its poll
# counter. A shell function has no locals, so a helper that reused a loop
# variable would corrupt it, and under the daemon's shell an arithmetic error
# kills the daemon. That happened once: a release left a path in the counter.
if [ "${1:-}" = "--restoretest" ]; then
  fake=${TMPDIR:-/tmp}/guard-restoretest-$$
  mkdir -p "$fake"
  CPUFREQ_ROOT=$fake/cpufreq
  SAVE=$fake/cpufreq.saved
  LOG=$fake/guard.log
  rt_fail=0
  # The baseline a start writes now: the maximum, then the minimum that
  # stood beside it. The values are this device's resting limits.
  rt_bl="$CPUFREQ_ROOT/policy0 2265600 556800
$CPUFREQ_ROOT/policy7 3302400 672000
"
  # What v1.1 wrote: two fields, and no minimum to put back.
  rt_bl_old="$CPUFREQ_ROOT/policy0 2265600
$CPUFREQ_ROOT/policy7 3302400
"

  # A fresh tree with both policies where the clamp leaves them: maximum
  # and minimum both on the hardware floor, which is what the kernel does
  # when a cap is written below the minimum. The limits are this device's.
  rt_tree() {
    rm -rf "$CPUFREQ_ROOT"
    mkdir -p "$CPUFREQ_ROOT/policy0" "$CPUFREQ_ROOT/policy7"
    echo 364800 >"$CPUFREQ_ROOT/policy0/cpuinfo_min_freq"
    echo 2265600 >"$CPUFREQ_ROOT/policy0/cpuinfo_max_freq"
    echo 364800 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
    echo 364800 >"$CPUFREQ_ROOT/policy0/scaling_max_freq"
    echo 480000 >"$CPUFREQ_ROOT/policy7/cpuinfo_min_freq"
    echo 3302400 >"$CPUFREQ_ROOT/policy7/cpuinfo_max_freq"
    echo 480000 >"$CPUFREQ_ROOT/policy7/scaling_min_freq"
    echo 480000 >"$CPUFREQ_ROOT/policy7/scaling_max_freq"
  }

  # The same two policies as the system leaves them before any clamp.
  rt_rest() {
    rt_tree
    echo 556800 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
    echo 2265600 >"$CPUFREQ_ROOT/policy0/scaling_max_freq"
    echo 672000 >"$CPUFREQ_ROOT/policy7/scaling_min_freq"
    echo 3302400 >"$CPUFREQ_ROOT/policy7/scaling_max_freq"
  }

  # Writes the two files ($1 = mode, $2 = baseline; "-" for no file), runs
  # $3 if given, arms the loop's own variables, and runs a release from a
  # marked clamp.
  rt_release() {
    rt_tree
    RESTORE=$fake/absent
    BASELINE=$fake/absent
    [ "$1" = "-" ] || { RESTORE=$fake/cpufreq.restore; printf '%b' "$1" >"$RESTORE"; }
    [ "$2" = "-" ] || { BASELINE=$fake/cpufreq.baseline; printf '%b' "$2" >"$BASELINE"; }
    [ -z "${3:-}" ] || $3
    printf "" >"$SAVE" 2>/dev/null
    n=7 grace=3 hot=2 over=1 clamped=1 own=0
    release_cpu
  }

  # $1 = case, $2 = policy0 wanted, $3 = policy7 wanted, $4 = tally wanted
  rt_expect() {
    read -r a <"$CPUFREQ_ROOT/policy0/scaling_max_freq"
    read -r b <"$CPUFREQ_ROOT/policy7/scaling_max_freq"
    t=$(tail -n 1 "$LOG")
    tally=wrong
    case "$t" in
      *" released cpufreq clamp: $4") tally=ok ;;
    esac
    if [ "$a" = "$2" ] && [ "$b" = "$3" ] && [ "$tally" = ok ]; then
      echo "ok   $1"
    else
      echo "FAIL $1 -> policy0=$a policy7=$b, $t"
      echo "     wanted policy0=$2 policy7=$3, tally $4"
      rt_fail=1
    fi
    if [ "$n" = 7 ] && [ "$grace" = 3 ] && [ "$hot" = 2 ] && [ "$over" = 1 ] &&
       [ "$clamped" = 1 ] && [ "$own" = 0 ]; then
      echo "ok   $1 leaves the loop state alone"
    else
      echo "FAIL $1 changed the loop state: n=$n grace=$grace hot=$hot over=$over clamped=$clamped own=$own"
      rt_fail=1
    fi
    # The loop's own next step. When a release left a path in the counter,
    # this is where the daemon died.
    n=$((n + 1))
    if [ $((n % 10)) -eq 8 ]; then
      echo "ok   $1 lets the loop count on"
    else
      echo "FAIL $1 left the poll counter at $n"
      rt_fail=1
    fi
  }

  # $1 = case, $2 = policy0 minimum wanted, $3 = policy7 minimum wanted.
  rt_min() {
    read -r rt_a <"$CPUFREQ_ROOT/policy0/scaling_min_freq"
    read -r rt_b <"$CPUFREQ_ROOT/policy7/scaling_min_freq"
    if [ "$rt_a" = "$2" ] && [ "$rt_b" = "$3" ]; then
      echo "ok   $1 minimums -> $rt_a/$rt_b"
    else
      echo "FAIL $1 minimums -> policy0=$rt_a policy7=$rt_b, wanted policy0=$2 policy7=$3"
      rt_fail=1
    fi
  }

  # $1 = case, $2..$5 = policy0 minimum and maximum, policy7 minimum and
  # maximum wanted after a clamp.
  rt_pin() {
    read -r rt_a <"$CPUFREQ_ROOT/policy0/scaling_min_freq"
    read -r rt_b <"$CPUFREQ_ROOT/policy0/scaling_max_freq"
    read -r rt_c <"$CPUFREQ_ROOT/policy7/scaling_min_freq"
    read -r rt_d <"$CPUFREQ_ROOT/policy7/scaling_max_freq"
    if [ "$rt_a" = "$2" ] && [ "$rt_b" = "$3" ] && [ "$rt_c" = "$4" ] && [ "$rt_d" = "$5" ]; then
      echo "ok   $1 -> policy0 $rt_a/$rt_b policy7 $rt_c/$rt_d"
    else
      echo "FAIL $1 -> policy0 min=$rt_a max=$rt_b, policy7 min=$rt_c max=$rt_d"
      echo "     wanted policy0 min=$2 max=$3, policy7 min=$4 max=$5"
      rt_fail=1
    fi
  }

  # Stands in for the rule measured on this device: a write that would raise
  # a policy's minimum above its maximum is rejected, so a boost cannot lift
  # a cap that sits on the hardware floor. The fake tree has no kernel of
  # its own, so the test has to be the kernel here.
  rt_boost() {
    read -r rt_hi <"$1/scaling_max_freq"
    [ "$2" -gt "$rt_hi" ] && return 0
    echo "$2" >"$1/scaling_min_freq"
  }

  # $1 = case, $2 = text the last two log lines have to carry.
  rt_note() {
    rt_t=$(tail -n 2 "$LOG")
    case "$rt_t" in
      *"$2"*) echo "ok   $1 logged: $2" ;;
      *) echo "FAIL $1 did not log: $2"; rt_fail=1 ;;
    esac
  }

  rt_release "policy0=1246080\npolicy7=1816320\ngpu=422000000\n" "$rt_bl"
  rt_expect "mode names both policies" 1246080 1816320 "mode=2 baseline=0 maximum=0 untouched=0"
  rt_min "mode names both policies" 556800 672000

  rt_release "policy0=1246080\n" "$rt_bl"
  rt_expect "mode names one, the baseline has the other" 1246080 3302400 "mode=1 baseline=1 maximum=0 untouched=0"
  rt_min "mode names one, the baseline has the other" 556800 672000

  rt_release "-" "$rt_bl"
  rt_expect "no mode, the baseline has both" 2265600 3302400 "mode=0 baseline=2 maximum=0 untouched=0"
  rt_min "no mode, the baseline has both" 556800 672000

  rt_release "" ""
  rt_expect "empty mode and empty baseline" 2265600 3302400 "mode=0 baseline=0 maximum=2 untouched=0"
  rt_min "empty mode and empty baseline" 364800 480000

  rt_release "policy0=abc\npolicy9=1000000\npolicy7=18\n" "-"
  rt_expect "garbage mode, no baseline" 2265600 3302400 "mode=0 baseline=0 maximum=2 untouched=0"
  rt_min "garbage mode, no baseline" 364800 480000

  rt_release "policy0=18\npolicy7=3302400\n" "$rt_bl"
  rt_expect "one mode value below the minimum" 2265600 3302400 "mode=1 baseline=1 maximum=0 untouched=0"
  rt_min "one mode value below the minimum" 556800 672000

  rt_release "policy0=99999999\npolicy7=1816320\n" "-"
  rt_expect "mode above the hardware maximum" 2265600 1816320 "mode=2 baseline=0 maximum=0 untouched=0"
  rt_min "mode above the hardware maximum" 364800 480000

  rt_release "policy0=1246080\npolicy7=1816320" "-"
  rt_expect "mode cut off before its last newline" 1246080 3302400 "mode=1 baseline=0 maximum=1 untouched=0"
  rt_min "mode cut off before its last newline" 364800 480000

  rt_release "-" "policy0 2265600\npolicy7 not-a-number\n"
  rt_expect "baseline with a bad value" 2265600 3302400 "mode=0 baseline=1 maximum=1 untouched=0"
  rt_min "baseline with a bad value" 364800 480000

  # A baseline captured while the policies were pinned holds the clamp
  # value in both fields. It must not be believed: the policy would stay
  # there for good, and nothing raises a cap before a reboot.
  rt_release "-" "$CPUFREQ_ROOT/policy0 364800 364800
$CPUFREQ_ROOT/policy7 3302400 672000
"
  rt_expect "baseline holding the hardware floor" 2265600 3302400 "mode=0 baseline=1 maximum=1 untouched=0"
  rt_min "baseline holding the hardware floor" 364800 672000

  rt_release "-" "$CPUFREQ_ROOT/policy0 2265600
$CPUFREQ_ROOT/policy7 3302400"
  rt_expect "baseline cut off before its last newline" 2265600 3302400 "mode=0 baseline=1 maximum=1 untouched=0"
  rt_min "baseline cut off before its last newline" 364800 480000

  rt_release "-" "-" "rm $CPUFREQ_ROOT/policy7/cpuinfo_max_freq"
  rt_expect "a policy whose limits cannot be read" 2265600 480000 "mode=0 baseline=0 maximum=1 untouched=1"
  rt_min "a policy whose limits cannot be read" 364800 480000

  # --- a baseline written by v1.1 ---
  # The module is already installed on a device, so a baseline from v1.1 is
  # two fields. It restores the maximum exactly as it always did and says
  # nothing about the minimum, which stays where the clamp left it.
  rt_release "-" "$rt_bl_old"
  rt_expect "an old two-field baseline" 2265600 3302400 "mode=0 baseline=2 maximum=0 untouched=0"
  rt_min "an old two-field baseline" 364800 480000

  # The same file holding the value v1.1 pinned to. It used to be rejected
  # for not being above the minimum the clamp had left; the clamp now sits
  # on the hardware floor, so the value is above it and is believed.
  # Nothing stays pinned: 556800 is a cap, not the floor, and the toolbox's
  # next mode write or a reboot raises it again.
  rt_release "-" "$CPUFREQ_ROOT/policy0 556800
$CPUFREQ_ROOT/policy7 3302400
"
  rt_expect "an old baseline holding the v1.1 clamp minimum" 556800 3302400 "mode=0 baseline=2 maximum=0 untouched=0"
  rt_min "an old baseline holding the v1.1 clamp minimum" 364800 480000

  # An old baseline holding the floor itself is still rejected, and that
  # policy is released to its hardware maximum.
  rt_release "-" "$CPUFREQ_ROOT/policy0 364800
$CPUFREQ_ROOT/policy7 3302400
"
  rt_expect "an old baseline holding the hardware floor" 2265600 3302400 "mode=0 baseline=1 maximum=1 untouched=0"
  rt_min "an old baseline holding the hardware floor" 364800 480000

  # --- a minimum that cannot go back ---
  # The toolbox published a cap below the minimum this policy had at start.
  # Writing that minimum back would be rejected by the kernel, so it is
  # left where the clamp put it, and the release says so.
  rt_release "policy0=400000\npolicy7=1816320\n" "$rt_bl"
  rt_expect "a mode cap below the baseline minimum" 400000 1816320 "mode=2 baseline=0 maximum=0 untouched=0"
  rt_min "a mode cap below the baseline minimum" 364800 672000
  rt_note "a mode cap below the baseline minimum" "minimums not restored: 1"

  # --- pin_cpu ---
  # A boost holds policy0's minimum up at 1248000, which is where the old
  # clamp put the cap and lowered nothing.
  rt_rest
  echo 1248000 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
  pin_cpu
  rt_pin "pin_cpu pins to the hardware floor while a boost holds the minimum up" 364800 364800 480000 480000

  # With the cap on the floor, a boost cannot lift the minimum back.
  rt_rest
  pin_cpu
  rt_boost "$CPUFREQ_ROOT/policy0" 1248000
  rt_pin "a boost cannot lift a cap that sits on the hardware floor" 364800 364800 480000 480000

  # And a boost that does get through does not survive the next poll,
  # because pin_cpu reads the hardware floor and not the minimum as it
  # stands.
  rt_rest
  pin_cpu
  echo 1248000 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
  pin_cpu
  rt_pin "a boost that lands does not survive the next poll" 364800 364800 480000 480000

  # No cpuinfo_min_freq on this policy at all, in a root of its own so
  # that nothing has to be removed for the case to be true. The guard
  # falls back to what v1.1 did and pins to the minimum it can read,
  # rather than skipping a policy that would then run uncapped.
  CPUFREQ_ROOT=$fake/cpufreq-nofloor
  mkdir -p "$CPUFREQ_ROOT/policy0"
  echo 1248000 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
  echo 2265600 >"$CPUFREQ_ROOT/policy0/scaling_max_freq"
  echo 2265600 >"$CPUFREQ_ROOT/policy0/cpuinfo_max_freq"
  pin_cpu
  read -r rt_a <"$CPUFREQ_ROOT/policy0/scaling_min_freq"
  read -r rt_b <"$CPUFREQ_ROOT/policy0/scaling_max_freq"
  if [ "$rt_a" = 1248000 ] && [ "$rt_b" = 1248000 ]; then
    echo "ok   pin_cpu falls back to the minimum with no hardware floor -> $rt_a/$rt_b"
  else
    echo "FAIL pin_cpu falls back to the minimum with no hardware floor -> min=$rt_a max=$rt_b, wanted 1248000/1248000"
    rt_fail=1
  fi
  CPUFREQ_ROOT=$fake/cpufreq

  # --- the start-time check, against the same tree ---
  # $1..$4 = policy0 min, policy0 max, policy7 min, policy7 max
  rt_caps() {
    echo "$1" >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
    echo "$2" >"$CPUFREQ_ROOT/policy0/scaling_max_freq"
    echo "$3" >"$CPUFREQ_ROOT/policy7/scaling_min_freq"
    echo "$4" >"$CPUFREQ_ROOT/policy7/scaling_max_freq"
  }

  # $1 = case, $2 = "pinned" or "free"
  rt_pinned() {
    if caps_pinned; then got=pinned; else got=free; fi
    if [ "$got" = "$2" ]; then
      echo "ok   $1 -> $got"
    else
      echo "FAIL $1 -> $got, wanted $2"
      rt_fail=1
    fi
  }

  rt_release "-" "$rt_bl"
  rt_caps 364800 364800 480000 480000
  rt_pinned "the new clamp, minimum and maximum on the hardware floor" pinned
  rt_caps 1248000 1248000 480000 480000
  rt_pinned "a boost on one policy, a clamp on the other" pinned
  rt_caps 1248000 1248000 3302400 3302400
  rt_pinned "a boost, minimum and maximum at a high value" free
  rt_caps 556800 2265600 672000 3302400
  rt_pinned "nothing on its minimum" free
  rt_caps 556800 2265600 480000 480000
  rt_pinned "one policy on the hardware floor" pinned
  rt_caps 556800 556800 672000 672000
  rt_pinned "a v1.1 clamp, on the resting minimum rather than the floor" free
  RESTORE=$fake/cpufreq.restore
  printf 'policy0=1246080\npolicy7=1816320\n' >"$RESTORE"
  rt_caps 1246080 1246080 480000 1816320
  rt_pinned "a boost up to a mode cap is not a clamp" free
  rt_caps 364800 364800 480000 1816320
  rt_pinned "a clamp under a mode cap" pinned
  RESTORE=$fake/absent

  rm -rf "$fake"
  if [ "$rt_fail" = 0 ]; then echo "restoretest passed"; exit 0; fi
  echo "restoretest FAILED"
  exit 1
fi

# Drives the real clamp and release against the real cpufreq nodes, then
# checks that the caps and the minimums came back to where they started.
#
# This is the one path that cannot be exercised with synthetic temperatures,
# because reaching 103 C for three consecutive seconds means heating the
# device for real, and pushing further risks the 110 C power-off. Run it by
# hand; it is deliberately not part of --selftest, which leaves the fan and
# the cpufreq limits alone.
#
# It is refused while a clamp is in effect, because it would take the clamp
# marker away and overwrite the baseline the daemon needs to release that
# clamp. Check --status first: it must say clamped=no. The daemon's own
# baseline is never touched; the test keeps its own.
#
# A boost is not forced here: nothing on this image lets the test raise a
# cluster's minimum on demand. What it proves is that the clamp lands on the
# hardware floor, that a cap put back by hand is clamped again, and that the
# release returns both limits.
if [ "${1:-}" = "--clamptest" ]; then
  if [ -f "$SAVE" ]; then
    echo "clamptest refused: a clamp is in effect. Wait for --status to report clamped=no."
    exit 1
  fi
  P=$CPUFREQ_ROOT/policy7
  BASELINE=${TMPDIR:-/tmp}/guard-clamptest-$$
  save_baseline
  read -r before <"$P/scaling_max_freq"
  read -r before_lo <"$P/scaling_min_freq"
  read -r floor 2>/dev/null <"$P/cpuinfo_min_freq" || floor=""
  clamp_cpu
  read -r clamped <"$P/scaling_max_freq"
  read -r clamped_lo <"$P/scaling_min_freq"
  # While the clamp is wanted it is re-written every poll, so a higher cap put
  # back by anything else lasts less than one poll.
  echo "$before" >"$P/scaling_max_freq"
  pin_cpu
  read -r repinned <"$P/scaling_max_freq"
  release_cpu
  read -r after <"$P/scaling_max_freq"
  read -r after_lo <"$P/scaling_min_freq"
  rm -f "$BASELINE"
  echo "before=$before/$before_lo clamped=$clamped/$clamped_lo repinned=$repinned after=$after/$after_lo floor=$floor"
  if [ "$before" = "$after" ] && [ "$before_lo" = "$after_lo" ] &&
     [ "$clamped" = "$repinned" ] && [ "$clamped" = "$floor" ] &&
     [ "$clamped_lo" = "$floor" ] && [ "$clamped" != "$before" ]; then
    echo "clamptest passed"
    exit 0
  fi
  echo "clamptest FAILED: the limits did not return to $before/$before_lo, or the clamp did not hold at the hardware floor $floor"
  exit 1
fi

# Exercise the thresholds, the debounce and the single-instance check.
# It leaves the fan and the cpufreq limits alone, so it is safe to run on a
# device that is hot. It does create a scratch directory, start one stand-in
# process, and remove both.
if [ "${1:-}" = "--selftest" ]; then
  fail=0
  expect() {
    if [ "$2" = "$3" ]; then
      echo "ok   $1 -> $2"
    else
      echo "FAIL $1 -> $2, wanted $3"
      fail=1
    fi
  }

  for c in "30000 20 0 0" "39999 20 0 0" "40000 35 0 0" "49999 35 0 0" \
    "50000 50 0 0" "59999 50 0 0" "60000 65 0 0" "69999 65 0 0" \
    "70000 80 0 0" "79999 80 0 0" "80000 99 0 0" "95999 99 0 0" \
    "96000 99 0 0" "102999 99 0 0" "103000 99 1 0" "109999 99 1 0" \
    "110000 99 1 1" "120000 99 1 1"; do
    set -- $c
    want="$2/$3/$4"
    decide "$1"
    expect "decide $1" "$duty/$clamp/$poweroff" "$want"
  done

  # One bogus sample must not pin the CPU or power the device off.
  hot=0; over=0; clamped=0
  step 103000 0
  expect "single 103 C spike" "$do_clamp/$do_poweroff" "0/0"
  step 50000 0
  expect "spike then cool" "$do_clamp/$do_release/$do_poweroff" "0/0/0"

  # Normal full-speed benchmark hotspots stay below the clamp band.
  hot=0; over=0; clamped=0
  step 96000 0; step 96000 0; step 96000 0
  expect "sustained 96 C does not clamp" "$do_clamp/$do_poweroff" "0/0"
  hot=0; over=0; clamped=0
  step 102999 0; step 102999 0; step 102999 0
  expect "sustained 102999 does not clamp" "$do_clamp/$do_poweroff" "0/0"

  # Two seconds over 103 C is not enough; three pins the CPU.
  hot=0; over=0; clamped=0
  step 103000 0; step 103000 0
  expect "two at 103 C" "$do_clamp" "0"
  step 103000 0
  expect "three at 103 C" "$do_clamp" "1"

  # The clamp band can run indefinitely without requesting a poweroff.
  hot=0; over=0; clamped=0
  step 109999 0; step 109999 0; step 109999 0
  expect "sustained 109999 clamps without powering off" "$do_clamp/$do_poweroff" "1/0"

  # Two seconds over 110 C is not enough, three is.
  hot=0; over=0; clamped=0
  step 110000 0; step 110000 0
  expect "two at 110 C" "$do_poweroff" "0"
  step 110000 0
  expect "three at 110 C" "$do_poweroff" "1"

  # Nothing pins or powers off during the startup grace.
  hot=0; over=0; clamped=0
  step 110000 "$GRACE"; step 110000 "$GRACE"; step 110000 "$GRACE"
  expect "inside grace" "$do_clamp/$do_poweroff" "0/0"

  # --- helper liveness ---
  # A counter that keeps advancing means the helper owns the fan.
  helper_stall=0
  helper_liveness 1 ""
  expect "first heartbeat seen" "$helper_owns" "1"
  helper_liveness 2 1
  expect "heartbeat advancing" "$helper_owns" "1"
  helper_liveness 3 2
  expect "heartbeat still advancing" "$helper_owns" "1"

  # Four unchanged polls is not enough; five is.
  helper_liveness 3 3
  helper_liveness 3 3
  helper_liveness 3 3
  helper_liveness 3 3
  expect "four stalled polls" "$helper_owns" "1"
  helper_liveness 3 3
  expect "five stalled polls" "$helper_owns" "0"

  # A counter that starts moving again recovers.
  helper_liveness 4 3
  expect "heartbeat recovers" "$helper_owns" "1"

  # A missing file hands the fan back at once. Nothing is writing it, so
  # there is no helper to yield to, and five seconds of yielding to a helper
  # that is not there is five seconds of nobody driving the fan.
  helper_stall=0
  helper_liveness "" ""
  expect "a missing heartbeat" "$helper_owns" "0"
  helper_liveness "" ""
  expect "still missing" "$helper_owns" "0"

  # Garbage is the same: nothing readable means nothing is advancing.
  helper_stall=0
  helper_liveness "not-a-number" "not-a-number"
  expect "garbage heartbeat" "$helper_owns" "0"

  # A heartbeat that appears takes the fan back.
  helper_liveness 1 ""
  expect "a heartbeat appears" "$helper_owns" "1"

  # A dead sensor set must be distinguishable from a cold one, or every
  # sensor failing would look like a cold device and drive the fan to its
  # minimum instead of its maximum.
  selftest_tmp=${TMPDIR:-/tmp}
  [ -d "$selftest_tmp" ] && [ -w "$selftest_tmp" ] || selftest_tmp=/data/local/tmp
  fake=$selftest_tmp/guard-selftest-$$
  mkdir -p "$fake/z1" "$fake/z2"
  echo 0 >"$fake/z1/temp"
  echo -40960 >"$fake/z2/temp"
  saved_zones=$ZONES
  ZONES="$fake/z1 $fake/z2"
  read_temp
  expect "all sensors dead" "$valid" "0"
  echo 45500 >"$fake/z1/temp"
  read_temp
  expect "one sensor alive" "$valid/$hottest" "1/45500"
  ZONES=$saved_zones

  # --- baseline validity and early-boot refresh ---
  st_validity() {
    if baseline_has_valid_mins; then st_valid=valid; else st_valid=invalid; fi
  }
  st_saved_cpufreq=$CPUFREQ_ROOT
  st_saved_baseline=$BASELINE
  CPUFREQ_ROOT=$fake/cpufreq-selftest
  BASELINE=$fake/cpufreq.baseline
  mkdir -p "$CPUFREQ_ROOT/policy0" "$CPUFREQ_ROOT/policy7"
  printf '%s\n' \
    "$CPUFREQ_ROOT/policy0 2265600 556800" \
    "$CPUFREQ_ROOT/policy7 3302400 672000" >"$BASELINE"
  st_validity
  expect "baseline with two valid policy lines" "$st_valid" "valid"

  printf '%s\n' "$CPUFREQ_ROOT/policy0 2265600" >"$BASELINE"
  st_validity
  expect "two-field baseline has no valid minimum" "$st_valid" "invalid"
  printf '%s\n' "$CPUFREQ_ROOT/policy0 2265600 2265600" >"$BASELINE"
  st_validity
  expect "boot-boost baseline with equal minimum and maximum" "$st_valid" "invalid"
  printf '%s\n' "$CPUFREQ_ROOT/policy0 556800 2265600" >"$BASELINE"
  st_validity
  expect "baseline with minimum above maximum" "$st_valid" "invalid"
  printf '%s\n' "$CPUFREQ_ROOT/policy0 2265600 nope" >"$BASELINE"
  st_validity
  expect "baseline with a non-numeric minimum" "$st_valid" "invalid"
  printf '%s\n' "$CPUFREQ_ROOT/policy0 2265600 556800 extra" >"$BASELINE"
  st_validity
  expect "baseline with more than three fields" "$st_valid" "invalid"
  printf "" >"$BASELINE"
  st_validity
  expect "empty baseline" "$st_valid" "invalid"
  rm -f "$BASELINE"
  st_validity
  expect "missing baseline" "$st_valid" "invalid"

  # Boot boost holds policy0's minimum at its maximum. The first capture is
  # deliberately incomplete, and must not be marked ready for release.
  echo 2265600 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
  echo 2265600 >"$CPUFREQ_ROOT/policy0/scaling_max_freq"
  echo 672000 >"$CPUFREQ_ROOT/policy7/scaling_min_freq"
  echo 3302400 >"$CPUFREQ_ROOT/policy7/scaling_max_freq"
  n=7
  save_baseline
  expect "boot-boost capture is not ready" "$baseline_ready" "0"
  st_validity
  expect "boot-boost capture is not a valid minimum baseline" "$st_valid" "invalid"
  st_line=$(sed -n '1p' "$BASELINE")
  expect "boot-boost capture records the poisoned policy for later refresh" \
    "$st_line" "$CPUFREQ_ROOT/policy0 2265600 2265600"

  # A baseline from before the boost is better than a poisoned capture.
  printf '%s\n' \
    "$CPUFREQ_ROOT/policy0 2265600 556800" \
    "$CPUFREQ_ROOT/policy7 3302400 672000" >"$BASELINE"
  st_good=$(cat "$BASELINE")
  save_baseline
  expect "valid baseline survives a boot-boost refresh" "$(cat "$BASELINE")" "$st_good"
  expect "preserved baseline is still not ready while boost remains" "$baseline_ready" "0"

  # Once boot boost ends, the same refresh captures real resting minimums.
  echo 556800 >"$CPUFREQ_ROOT/policy0/scaling_min_freq"
  save_baseline
  expect "resting refresh becomes ready" "$baseline_ready" "1"
  st_validity
  expect "resting refresh has valid minimums" "$st_valid" "valid"
  st_line=$(sed -n '1p' "$BASELINE")
  expect "resting refresh replaces the poisoned minimum" \
    "$st_line" "$CPUFREQ_ROOT/policy0 2265600 556800"
  expect "baseline helpers leave the poll counter alone" "$n" "7"

  CPUFREQ_ROOT=$st_saved_cpufreq
  BASELINE=$st_saved_baseline

  # --- dynamic fan resolution ---
  saved_hwmon_root=$HWMON_ROOT
  saved_fan=$FAN
  HWMON_ROOT=$fake/hwmon

  rm -rf "$HWMON_ROOT"
  mkdir -p "$HWMON_ROOT/hwmon0" "$HWMON_ROOT/hwmon2"
  echo AC0 >"$HWMON_ROOT/hwmon0/name"
  echo pwmfan >"$HWMON_ROOT/hwmon2/name"
  printf "" >"$HWMON_ROOT/hwmon2/fan1_state"
  resolve_fan
  expect "pwmfan on a numbered hwmon" "$FAN" "$fake/hwmon/hwmon2/fan1_state"

  rm -rf "$HWMON_ROOT"
  mkdir -p "$HWMON_ROOT/hwmon0" "$HWMON_ROOT/hwmon1"
  echo pwmfan >"$HWMON_ROOT/hwmon0/name"
  echo pwmfan >"$HWMON_ROOT/hwmon1/name"
  printf "" >"$HWMON_ROOT/hwmon1/fan1_state"
  resolve_fan
  expect "pwmfan without fan1_state is skipped" "$FAN" "$fake/hwmon/hwmon1/fan1_state"

  rm -rf "$HWMON_ROOT"
  mkdir -p "$HWMON_ROOT/hwmon0"
  echo AC0 >"$HWMON_ROOT/hwmon0/name"
  resolve_fan
  expect "no pwmfan falls back to hwmon0" "$FAN" "$fake/hwmon/hwmon0/fan1_state"

  HWMON_ROOT=$saved_hwmon_root
  FAN=$saved_fan

  # --- single instance ---
  # A pid file is only believed when that pid is the daemon: this script, run
  # by a shell, with no argument. The number alone proves nothing: the file
  # survives a reboot, and the next boot reuses the number for something
  # else. That once left the guard unstarted with its pid file pointing at a
  # vendor daemon.
  printf "#!/system/bin/sh\nsleep 30\n" >"$fake/decoy.sh"
  sh "$fake/decoy.sh" &
  decoy=$!
  # The child carries this run's command line until its own exec completes.
  i=0
  while [ "$i" -lt 50 ]; do
    case "$(tr "\0" " " 2>/dev/null <"/proc/$decoy/cmdline")" in
      *" $fake/decoy.sh ") break ;;
    esac
    i=$((i + 1))
    sleep 0.1
  done
  is_guard "$decoy" "$fake/decoy.sh"
  expect "a stand-in run by a shell is itself" "$guard_pid" "$decoy"
  is_guard "$decoy" "$0"
  expect "the stand-in is not the guard" "$guard_pid" ""
  is_guard "$$" "$0"
  expect "this test run is not the daemon" "$guard_pid" ""
  is_guard 1 "$0"
  expect "pid 1 is not the guard" "$guard_pid" ""
  is_guard "" "$0"
  expect "no pid is not the guard" "$guard_pid" ""
  is_guard abc "$0"
  expect "text is not a pid" "$guard_pid" ""

  # The same answers through the pid file, which is how the daemon uses it.
  saved_pidfile=$PIDFILE
  saved_script=$guard_script
  PIDFILE=$fake/guard.pid
  guard_script=$fake/decoy.sh
  echo "$decoy" >"$PIDFILE"
  find_guard
  expect "pid file naming the daemon" "$guard_pid" "$decoy"
  guard_script=$saved_script
  echo "$decoy" >"$PIDFILE"
  find_guard
  expect "pid file naming another process" "$guard_pid" ""
  echo "$$" >"$PIDFILE"
  find_guard
  expect "pid file naming this test run" "$guard_pid" ""
  echo 1 >"$PIDFILE"
  find_guard
  expect "pid file naming pid 1" "$guard_pid" ""
  printf "" >"$PIDFILE" 2>/dev/null
  find_guard
  expect "empty pid file" "$guard_pid" ""
  echo "not a pid" >"$PIDFILE"
  find_guard
  expect "pid file holding text" "$guard_pid" ""
  PIDFILE=$saved_pidfile
  kill "$decoy" 2>/dev/null
  wait "$decoy" 2>/dev/null

  # --- a clamp resumed at start ---
  # A guard that starts on a clamp left by the one before keeps it while the
  # temperature alone still asks for it, grace period or no, and releases it
  # on the first cool poll.
  hot=0; over=0; clamped=1
  step 110000 "$GRACE"; step 110000 "$GRACE"; step 110000 "$GRACE"
  expect "a resumed clamp survives a hot poll in grace" "$do_release" "0"
  step 110000 0; step 110000 0; step 110000 0
  expect "a resumed clamp survives a hot poll after grace" "$do_release" "0"
  step 50000 "$GRACE"
  expect "a resumed clamp is released on the first cool poll" "$do_release" "1"
  expect "and nothing is re-clamped on that poll" "$do_clamp" "0"
  rm -rf "$fake"

  # A live helper must never suppress the emergency ladder.
  helper_owns=1
  hot=0; over=0; clamped=0
  step 110000 0; step 110000 0; step 110000 0
  expect "ladder overrides a live helper" "$do_poweroff" "1"

  if [ "$fail" = 0 ]; then echo "selftest passed"; else echo "selftest FAILED"; fi
  exit "$fail"
fi

# Fewer than four curated zones means the kernel is not exposing what this
# device normally does. Starting anyway would leave the ladder deciding on a
# sensor set too small to trust.
zone_count=$(echo $ZONES | wc -w)
if [ "$zone_count" -lt 4 ]; then
  log "only $zone_count cpu or gpu thermal zones found, exiting"
  exit 1
fi

# Keep the log from growing without bound across reboots.
[ -f "$LOG" ] && tail -n 200 "$LOG" >"$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"

# One guard at a time, however many times something starts it: a second copy
# would fight the first over the same fan node and the same clamp bookkeeping.
find_guard
if [ -n "$guard_pid" ]; then
  log "already running as pid $guard_pid, exiting"
  exit 0
fi
echo $$ >"$PIDFILE"
# From here the daemon's own errors go to its log. A shell error can end the
# daemon, and without this it would end without a trace. The log is opened
# once in a subshell first: a redirection that fails on "exec" is itself a
# fatal error, and a daemon that cannot open its log must still run.
if ( : 2>>"$LOG" ) 2>/dev/null; then exec 2>>"$LOG"; fi

clamped=0
baseline_ready=0
if caps_pinned; then
  # The policies are on their minimum, so a clamp is in effect whoever put it
  # there: a guard that was stopped while clamped, or one restarted over a
  # clamp. Resume it, and keep the baseline from before the clamp began. One
  # captured now would hold the clamp itself.
  clamped=1
  printf "" >"$SAVE" 2>/dev/null
  log "found the CPU pinned, resuming the clamp"
else
  # A marker with nothing pinned behind it was left by an earlier boot.
  # Nothing is pinned, so there is nothing to release.
  rm -f "$SAVE"
  save_baseline
fi
log "started, watching $(echo $ZONES | wc -w) zones"

hot=0
over=0
own=1
n=0
grace=$GRACE
helper_stall=0
helper_owns=0
last_beat=""
app_owns=0
no_reading=0

while :; do
  [ -d "$MOD" ] || exit 0
  read_temp

  if [ "$valid" -eq 0 ]; then
    # No sensor is reporting. There is no temperature to compare against, so
    # the ladder cannot act; the safe answer is maximum cooling rather than
    # treating the absence of a reading as cold.
    if [ "$no_reading" -eq 0 ]; then
      log "no valid thermal reading, forcing the fan to full"
    fi
    no_reading=$((no_reading + 1))
    set_fan 99
    sleep "$POLL"
    continue
  fi
  no_reading=0

  step "$hottest" "$grace"
  n=$((n + 1))
  [ "$grace" -gt 0 ] && grace=$((grace - 1))

  [ "$do_clamp" -eq 1 ] && { clamp_cpu; clamped=1; }
  [ "$do_release" -eq 1 ] && { release_cpu; clamped=0; }

  # While a clamp is wanted it is re-written on every poll. The toolbox helper
  # puts its mode's caps back on a mode change and at its own start, and one
  # such write would otherwise lift the clamp until the temperature had fallen
  # below 103 C and risen again.
  [ "$clamped" -eq 1 ] && pin_cpu

  # The helper's heartbeat is read every poll, with no fork, so a dead helper
  # is noticed in about five seconds rather than fifty.
  read -r beat <"$HELPER_BEAT" 2>/dev/null || beat=""
  helper_liveness "$beat" "$last_beat"
  last_beat="$beat"

  # pidof forks, so the app check stays at every tenth poll. The same cadence
  # refreshes a boot-boost baseline once the policies return to resting limits.
  if [ $((n % 10)) -eq 1 ]; then
    if [ "$clamped" -eq 0 ] && [ "$baseline_ready" -eq 0 ]; then
      save_baseline
    fi
    if controller_running; then app_owns=1; else app_owns=0; fi
  fi

  if [ "$app_owns" -eq 1 ] || [ "$helper_owns" -eq 1 ]; then
    want_own=0
  else
    want_own=1
  fi

  if [ "$want_own" != "$own" ]; then
    if [ "$want_own" -eq 0 ]; then
      log "fan controller took over"
    else
      log "no fan controller, taking the fan"
    fi
    own=$want_own
  fi

  if [ "$hottest" -ge 80000 ]; then
    # Emergency bands override whoever thinks it owns the fan.
    set_fan "$duty"
  else
    [ "$own" -eq 1 ] && set_fan "$duty"
  fi

  if [ "$do_poweroff" -eq 1 ]; then
    log "SHUTDOWN at $((hottest / 1000)) C"
    sync
    reboot -p
    sleep 30
  fi

  sleep "$POLL"
done
