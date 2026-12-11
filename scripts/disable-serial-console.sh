#!/usr/bin/env bash
# Stop the Android serial-console shell that posts "Serial console enabled".
#
# The kernel command line still contains console=ttyMSM0. ActivityManager
# posts the notification only when init.svc.console is still "running" at
# the end of boot. This installs a Magisk post-fs-data script that stops
# the service before that check, and stops it now. Root is required.
# The bootloader is not changed.

set -euo pipefail

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi

dest=/data/adb/post-fs-data.d/disable-serial-console.sh

# Root creates the file itself. Staging it in /data/local/tmp and copying it
# as root would let anything that can write that directory replace a script
# that init runs as root on every boot.
"${ADB}" shell "su -c 'mkdir -p /data/adb/post-fs-data.d && cat > ${dest}'" << 'EOF'
#!/system/bin/sh
# ActivityManager warns when init.svc.console is still running at the end
# of boot. The kernel command line keeps ttyMSM0; this only stops the
# Android console shell, which is what the warning measures.
setprop ctl.stop console
EOF

"${ADB}" shell "su -c 'chmod 755 ${dest} && chcon u:object_r:adb_data_file:s0 ${dest} && setprop ctl.stop console'"
got="$("${ADB}" shell getprop init.svc.console | tr -d '\r')"
echo "init.svc.console=${got:-stopped}"
if [[ -n "${got}" && "${got}" != "stopped" ]]; then
  echo "Console service is still ${got}." >&2
  exit 1
fi
echo "Serial console shell is stopped. The post-fs-data script runs again on the next boot."
