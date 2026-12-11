#!/usr/bin/env bash
# Apply every post-flash fix for this Sugar 1 Lineage install.
#
# No root needed:
#   soft keyboard, top-panel auto-rotate, 3-button navigation,
#   removal of the Sugar Console and HAAK shortcut stubs,
#   and the Sugar Console icon when you pass the real APK.
#
# Root needed (Magisk, with com.android.shell granted):
#   display overlays, bottom 3-button patch, permanent device identity,
#   serial-console stop, lower-screen rotation loop, and the Sugar Console
#   crash stop.
#
# After it finishes, reboot once. The overlays and the launcher patch
# load on that boot. The other pieces are already in effect.
#
# Usage:
#   scripts/apply-lineage-fixes.sh [--overlays-zip ZIP]
#   scripts/apply-lineage-fixes.sh [--overlays-zip ZIP] /path/to/OneXConsole.apk

set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
apk=""
overlays_zip=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --overlays-zip)
      overlays_zip="${2:-}"
      [[ -n "${overlays_zip}" ]] || { echo "--overlays-zip needs ZIP" >&2; exit 2; }
      shift 2
      ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; exit 2 ;;
    *)
      [[ -z "${apk}" ]] || { echo "Only one OneXConsole APK may be passed." >&2; exit 2; }
      apk="$1"
      shift
      ;;
  esac
done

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

"${here}/fix-soft-keyboard.sh"
"${here}/fix-screen-rotation.sh"
"${ADB}" shell settings put secure navigation_mode 0
nav="$("${ADB}" shell settings get secure navigation_mode | tr -d '\r')"
echo "navigation_mode=${nav} (0 is 3-button, 2 is gesture)"
if [[ "${nav}" != "0" ]]; then
  echo "Could not select 3-button navigation." >&2
  exit 1
fi
"${here}/remove-sugar-console-stub.sh"
"${here}/remove-haak-stub.sh"
if [[ -n "${apk}" ]]; then
  "${here}/fix-sugar-console-icon.sh" "${apk}"
fi

root="$("${ADB}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
if [[ "${root}" != *"uid=0(root)"* ]]; then
  cat >&2 << 'EOF'
The keyboard, top-screen rotation, and 3-button setting are applied.
The rest needs Magisk root from this computer's shell.

Install Magisk 31.1 by patching init_boot_b only. Do not patch boot.
Do not run the unlock command again. Confirming unlock wipes the phone.
Magisk shows no grant prompt. Open the app, Superuser, tap +, filter for
shell, and grant com.android.shell. Leave Zygisk off.
Check with: adb shell su -c id
The result must contain uid=0(root). Then run this script again.
EOF
  exit 1
fi

display_args=()
if [[ -n "${overlays_zip}" ]]; then
  display_args=(--prebuilt "${overlays_zip}")
fi
"${here}/fix-display-overlays.sh" "${display_args[@]}"
"${here}/fix-nav-bar-bottom.sh"
"${here}/fix-device-identity.sh"
"${here}/disable-serial-console.sh"
"${here}/sync-lower-panel-rotation.sh"
"${here}/stop-sugar-console-crash.sh"

cat << 'EOF'
Reboot once. The display overlays and the bottom-button launcher patch
load on that boot. Device identity then reaches Zygote and every app.
Keyboard, 3-button mode, serial-console stop, lower screen, and the Sugar
Console crash stop are already in effect.
EOF
