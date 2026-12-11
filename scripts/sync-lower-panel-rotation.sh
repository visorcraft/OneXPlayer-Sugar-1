#!/usr/bin/env bash
# Keep the smaller lower panel (display 1) on the same rotation as the top
# panel (display 0).
#
# The lower panel has no orientation sensor. Asking its activity for
# reverse landscape updates the requested orientation and leaves the
# picture where it was. Locking that panel's user rotation to the top
# panel's current rotation does turn the picture. While Ghost Galleon is
# resumed, its sensor file wins. Otherwise display 0's rotation wins, so
# the stock launcher can turn the lower panel too. This installs a Magisk
# service.d script so the loop starts again after every boot. A userdata
# wipe removes it.

set -euo pipefail

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi
if ! "${ADB}" get-state >/dev/null 2>&1; then
  echo "No adb device in the 'device' state." >&2
  exit 1
fi

DIR=/data/adb/sugar-lower-panel
DAEMON=${DIR}/sync-lower-panel-rotation.sh
LOG=${DIR}/rotation.log
BOOT=/data/adb/service.d/start-lower-panel.sh

# The daemon and its boot hook live in a root-owned directory, never in
# /data/local/tmp. /data/local/tmp is writable by the shell user, and the boot
# hook runs as root, so a script there is a root-escalation path: anything that
# can write that file gets root code execution at the next boot.
"${ADB}" shell "su -c 'mkdir -p ${DIR} && chmod 700 ${DIR} && mkdir -p /data/adb/service.d'"

# Root creates the file itself, so it never exists at a shell-writable path.
"${ADB}" shell "su -c 'cat > ${DAEMON}'" << 'EOF'
#!/system/bin/sh
# Display 1 has no orientation sensor. Lock it to display 0's rotation.
# Ghost Galleon publishes /data/local/tmp/gg-panel-rotation from the top
# sensor, and only for landscape. Honor 1 or 3 from that file while Ghost
# Galleon is resumed. Otherwise follow display 0, including portrait.
#
# The target is compared against the rotation display 1 is actually at, read
# from the same dumpsys, never against what this loop last asked for. A
# remembered value drifts: `wm` fails often enough here — the log is full of
# "Failure calling service window: Failed transaction" — and a loop that only
# acts when its own target changes never retries a command that did not land.
# That is how the lower panel ended up stuck in landscape while the top panel
# followed the sensor to portrait.
gg=0
tick=0
while true; do
  dump=$(dumpsys window displays 2>/dev/null)
  d0=$(printf '%s\n' "$dump" | awk '
    /Display: mDisplayId=0 / {p=1; next}
    /Display: mDisplayId=/ {p=0}
    p && match($0, /mRotation=[0-3]/) { print substr($0, RSTART+10, 1); exit }
  ')
  d1=$(printf '%s\n' "$dump" | awk '
    /Display: mDisplayId=1 / {p=1; next}
    /Display: mDisplayId=/ {p=0}
    p && match($0, /mRotation=[0-3]/) { print substr($0, RSTART+10, 1); exit }
  ')
  tick=$((tick + 1))
  if [ $((tick % 10)) -eq 1 ]; then
    if dumpsys activity activities 2>/dev/null | grep 'topResumedActivity' | grep -q ghostgalleon; then
      gg=1
    else
      gg=0
    fi
  fi
  rot=
  if [ "$gg" = 1 ]; then
    hinted=$(cat /data/local/tmp/gg-panel-rotation 2>/dev/null | tr -cd '0-9')
    case "$hinted" in
      1|3) rot=$hinted ;;
    esac
  fi
  if [ -z "$rot" ]; then
    case "$d0" in
      0|1|2|3) rot=$d0 ;;
    esac
  fi
  # Nothing to do unless the panel really is somewhere else, and never act on
  # a dump that did not parse.
  case "$rot:$d1" in
    [0-3]:[0-3])
      if [ "$rot" != "$d1" ]; then
        wm user-rotation -d 1 lock "$rot" >/dev/null 2>&1
        echo "lock $rot gg=$gg d0=$d0 d1=$d1"
        # Give the window manager a moment to commit before re-reading, so a
        # deferred rotation does not turn into a burst of identical commands.
        sleep 0.5
      fi
      ;;
  esac
  sleep 0.1
done
EOF
"${ADB}" shell "su -c 'chmod 755 ${DAEMON} && chcon u:object_r:adb_data_file:s0 ${DAEMON}'"

"${ADB}" shell "su -c 'cat > ${BOOT}'" << EOF
#!/system/bin/sh
# Magisk late-start. The loop must be backgrounded so boot is not blocked.
setsid /system/bin/sh ${DAEMON} >${LOG} 2>&1 </dev/null &
EOF
"${ADB}" shell "su -c 'chmod 755 ${BOOT} && chcon u:object_r:adb_data_file:s0 ${BOOT}'"

# The boot copy is root, so a shell pkill cannot replace it.
pids=$("${ADB}" shell "ps -A -o pid,args" | awk '/sync-lower-panel-rotation\.sh/ { print $1 }')
for pid in $pids; do
  "${ADB}" shell "su -c 'kill $pid'" || true
done
sleep 1
"${ADB}" shell "su -c 'setsid /system/bin/sh ${DAEMON} >${LOG} 2>&1 </dev/null &'"
sleep 2
echo "=== device log ==="
"${ADB}" shell "su -c 'cat ${LOG}'"
echo "=== lower panel ==="
"${ADB}" shell 'wm user-rotation -d 1' 2>&1 || \
  echo "lower panel (display 1) is not active right now; the daemon is installed and will sync it when enabled."
echo "Lower panel rotation follows the top panel, including portrait."
echo "Magisk service.d/start-lower-panel.sh starts it again on every boot."
