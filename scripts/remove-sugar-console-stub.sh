#!/usr/bin/env bash
# Leave one Sugar Console in the drawer.
#
# com.oxp.onexconsole is the real app. local.onexsugar.sugarconsole is a
# 49 KB shortcut stub with the same label, so the drawer lists Sugar Console
# twice. This removes the stub. The real app stays installed.

set -euo pipefail

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi

pkg=local.onexsugar.sugarconsole
if "${ADB}" shell pm path "${pkg}" >/dev/null 2>&1; then
  "${ADB}" uninstall "${pkg}"
  echo "Removed ${pkg}."
else
  echo "${pkg} is not installed."
fi

if "${ADB}" shell pm path com.oxp.onexconsole >/dev/null 2>&1; then
  echo "com.oxp.onexconsole is still installed."
else
  echo "com.oxp.onexconsole is not installed. Install OneXConsole, then run fix-sugar-console-icon.sh." >&2
  exit 1
fi
