#!/system/bin/sh
# Magisk late_start: every sysfs node exists by now, and a reboot is a long way
# behind us. setsid so the daemon outlives this script.
MOD=/data/adb/modules/sugar-thermal-guard

# Start it every time, without asking the pid file first.
#
# This used to skip the start when kill -0 succeeded on the pid in that file.
# The file survives reboots and the next boot reuses the number, so on some
# boots the pid belonged to an unrelated vendor daemon: the check passed, the
# guard never started, and nothing reported it. The guard now refuses to run
# twice by looking at the process, not the number, so starting it here is
# always the right thing to do.
setsid "$MOD/guard.sh" </dev/null >/dev/null 2>&1 &
