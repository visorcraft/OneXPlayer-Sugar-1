#!/usr/bin/env bash
# Put the 3-button bar on the bottom edge in landscape.
#
# Quickstep's DeviceProperties.getCanNavBarMove() returns the isPhone field.
# At sw540dp that field is true, and the compiled callers were inlined, so
# the framework overlay config_navBarCanMove=false does not move the bar.
# Forcing isPhone false also switches Quickstep to the tablet taskbar.
#
# This patches only the inlined getCanNavBarMove loads inside this GSI's
# prebuilt Launcher3QuickStep.odex (lineage-24.0-20261205, BuildID
# 353d2e052fd5b631f9c559f8d4bda88a10ec4510) so those four callers see false
# and keep the phone 3-button bar. The launcher apk is not replaced: a
# replacement apk makes PackageManager uninstall com.android.launcher3.
#
# The patched odex is mounted by the sugar-display Magisk module. Root is
# required. Reboot after it runs. Run scripts/fix-display-overlays.sh first
# so that module exists.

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

# 0 is the 3-button bar. 2 is gesture navigation, which has no bar to move.
"${ADB}" shell settings put secure navigation_mode 0
nav="$("${ADB}" shell settings get secure navigation_mode | tr -d '\r')"
echo "navigation_mode=${nav} (0 is 3-button, 2 is gesture)"
if [[ "${nav}" != "0" ]]; then
  echo "Could not select 3-button navigation." >&2
  exit 1
fi

mod=/data/adb/modules/sugar-display
odex_rel=system/system_ext/priv-app/Launcher3QuickStep/oat/arm64/Launcher3QuickStep.odex
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Root owns the staging directory. /data/local/tmp is writable by the shell
# user, so a file staged there could be swapped between the copy and the read.
# The read goes through root as well, because adb pull runs as the shell user
# and cannot traverse /data/adb at all: on a root-owned staging file it fails
# with "Permission denied", which is how this was found.
stagedir=/data/adb/sugar-navbar
"${ADB}" shell "su -c 'rm -rf ${stagedir} && mkdir -p ${stagedir} && chmod 700 ${stagedir}'"
if "${ADB}" shell "su -c 'test -f ${mod}/${odex_rel}'" >/dev/null 2>&1; then
  src="${mod}/${odex_rel}"
else
  src="/${odex_rel}"
fi
echo "Reading ${src} as root"
"${ADB}" exec-out "su -c 'cat ${src}'" > "${work}/Launcher3QuickStep.odex"

python3 - "${work}/Launcher3QuickStep.odex" << 'PY'
import struct, sys
path = sys.argv[1]
data = bytearray(open(path, "rb").read())
if len(data) != 34569248:
    sys.exit(f"unexpected odex size {len(data)}")
build = bytes.fromhex("353d2e052fd5b631f9c559f8d4bda88a10ec4510")
if data[976:976 + len(build)] != build:
    sys.exit("odex BuildID does not match lineage-24.0-20261205 Quickstep")
mov = struct.pack("<I", 0x52800000)  # mov w0, #0
# Getter: ldrb w0, [x1, #63]; ret  ->  mov w0, #0; ret
getter = 0x134B2E0
original_getter = bytes.fromhex("20fc4039c0035fd6")
patched_getter = mov + bytes.fromhex("c0035fd6")
cur = bytes(data[getter:getter + 8])
if cur == original_getter:
    data[getter:getter + 8] = patched_getter
elif cur != patched_getter:
    sys.exit(f"getter bytes {cur.hex()} are neither stock nor already patched")
# Inlined ldrb w0, [x0, #63] followed by cbz, in the four callers.
sites = {
    0x1656BEC: "createAllWindowParams",
    0x1662360: "setTaskbarWindowSize",
    0x1790688: "getUiLayoutter",
    0x1802D00: "getTaskbarPhoneDimensions",
}
stock = struct.pack("<I", 0x3940FC00)
for off, name in sites.items():
    word = data[off:off + 4]
    nxt = struct.unpack_from("<I", data, off + 4)[0]
    if (nxt & 0xFF000000) != 0x34000000:
        sys.exit(f"{name} at {off:#x} is not followed by cbz")
    if word == stock:
        data[off:off + 4] = mov
    elif word != mov:
        sys.exit(f"{name} bytes {word.hex()} are neither stock nor already patched")
open(path, "wb").write(data)
print("patched", path)
PY

remote=${stagedir}/Launcher3QuickStep.patched.odex
want=$(sha256sum "${work}/Launcher3QuickStep.odex" | cut -d" " -f1)
# Root writes the file itself. adb push runs as the shell user, which cannot
# write /data/adb, and a shell-writable staging path would be a root path.
"${ADB}" shell "su -c 'cat > ${remote}'" < "${work}/Launcher3QuickStep.odex"
# Verify the staged bytes are the artifact we patched before root installs it.
got=$("${ADB}" shell "su -c 'sha256sum ${remote}'" | cut -d" " -f1 | tr -d "\r")
if [[ "${got}" != "${want}" ]]; then
  echo "Staged odex does not match the patched file (${got} != ${want}); not installing." >&2
  "${ADB}" shell "su -c 'rm -rf ${stagedir}'" >/dev/null 2>&1 || true
  exit 1
fi
"${ADB}" shell "su -c 'mkdir -p ${mod}/system/system_ext/priv-app/Launcher3QuickStep/oat/arm64 && cp ${remote} ${mod}/${odex_rel} && chmod 644 ${mod}/${odex_rel} && rm -rf ${stagedir} && find /data/dalvik-cache -name \"*Launcher3QuickStep*\" -delete'"
echo "Installed ${mod}/${odex_rel}"
echo "Reboot so the running launcher maps the patched odex."
