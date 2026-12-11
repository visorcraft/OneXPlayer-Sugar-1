#!/usr/bin/env bash
# Stop Sugar Console from crash-looping on this Android 17 image.
#
# com.oxp.onexconsole starts MonitorService from BootBroadcastReceiver.
# MonitorService.onStartCommand calls InputManagerGlobal.getInstance(),
# which Android 17 does not have, so the process crashes and ActivityManager
# starts it again. Disabling those two components survives reboot. The app
# stays installed. Opening it can still crash for the same missing method.

set -euo pipefail

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi

pkg=com.oxp.onexconsole
if ! "${ADB}" shell pm path "${pkg}" >/dev/null 2>&1; then
  echo "Sugar Console is not installed. Nothing to disable."
  exit 0
fi

root="$("${ADB}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
if [[ "${root}" != *"uid=0(root)"* ]]; then
  echo "Shell is not root. Grant com.android.shell in Magisk Superuser, then run this again." >&2
  exit 1
fi

for component in \
  "${pkg}/${pkg}.keymapping.main.MonitorService" \
  "${pkg}/${pkg}.util.BootBroadcastReceiver"
do
  got="$("${ADB}" shell "su -c 'pm disable ${component}'" | tr -d '\r')"
  echo "${got}"
  if [[ "${got}" != *"disabled"* ]]; then
    echo "Could not disable ${component}." >&2
    exit 1
  fi
done
"${ADB}" shell am force-stop "${pkg}"
echo "Sugar Console stays installed. Its boot receiver and MonitorService are disabled."
