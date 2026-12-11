#!/usr/bin/env bash
# Show the soft keyboard even though the Sugar gamepad is a hardware keyboard.
#
# Generic.kl classifies the gamepad as KEYBOARD, and this GSI defaults
# show_ime_with_hard_keyboard to 0. LatinIME then stays hidden on the Wi-Fi
# password field. The setting is in userdata: it survives reboot and is
# cleared by `fastboot -w`.

set -euo pipefail

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi

ime=com.android.inputmethod.latin/.LatinIME

"${ADB}" shell settings put secure show_ime_with_hard_keyboard 1
"${ADB}" shell ime enable "${ime}" >/dev/null
"${ADB}" shell ime set "${ime}" >/dev/null

got="$("${ADB}" shell settings get secure show_ime_with_hard_keyboard | tr -d '\r')"
echo "show_ime_with_hard_keyboard=${got}"
if [[ "${got}" != "1" ]]; then
  echo "Soft keyboard flag did not stick." >&2
  exit 1
fi
echo "LatinIME is the default. Tap the text field again if it was already open."
