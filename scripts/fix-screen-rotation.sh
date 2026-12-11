#!/usr/bin/env bash
# Make screen rotation follow the device again.
#
# The launcher asks for SCREEN_ORIENTATION_NOSENSOR. That request wins over
# the accelerometer, so turning the Sugar, or using the quick-settings rotate
# tile, leaves the picture where it is.
#
# Do not enable fixed-to-user-rotation. That switch ignores the foreground
# app, so Ghost Galleon's sensor landscape cannot flip between landscape and
# upside-down landscape. It also blanks the second panel.
#
# Auto-rotate is turned on for the top panel and any lock there is cleared.
# A lock on that panel is what makes later tilts do nothing. Rotation 270
# is the upside-down landscape on this panel; do not pin the screen there.
# Display 1 has no sensor. Leave its user-rotation lock alone. The lower
# panel script owns that lock.
#
# These window-manager settings survive reboot. fastboot -w clears them.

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

echo "Main display: follow the accelerometer."
"${ADB}" shell wm set-ignore-orientation-request -d 0 reset >/dev/null
"${ADB}" shell wm fixed-to-user-rotation -d 0 default
"${ADB}" shell wm user-rotation -d 0 free
"${ADB}" shell settings put system accelerometer_rotation 1

if "${ADB}" shell wm fixed-to-user-rotation -d 1 >/dev/null 2>&1; then
  echo "Second display: fixed-to-user stays off. Its user-rotation lock is left in place."
  "${ADB}" shell wm fixed-to-user-rotation -d 1 default >/dev/null
fi

mode="$("${ADB}" shell wm user-rotation -d 0 | tr -d '\r')"
accel="$("${ADB}" shell settings get system accelerometer_rotation | tr -d '\r')"
fix="$("${ADB}" shell wm fixed-to-user-rotation -d 0 | tr -d '\r')"
echo "display 0: ${mode}; accelerometer_rotation=${accel}; fixed-to-user=${fix}"

if [[ "${mode}" != free* ]]; then
  echo "Auto-rotate did not turn on for the main display." >&2
  exit 1
fi
if [[ "${accel}" != "1" ]]; then
  echo "accelerometer_rotation is ${accel}, expected 1." >&2
  exit 1
fi
if [[ "${fix}" == "enabled" ]]; then
  echo "fixed-to-user-rotation is still enabled; Ghost Galleon cannot flip upside down." >&2
  exit 1
fi

echo "Auto-rotate is on. Turning the device changes the screen. The quick-settings tile locks and unlocks that."
