#!/usr/bin/env bash
# Make Sugar Console show its candy icon instead of the Android robot.
#
# Lineage has config_useRoundIcon, so the drawer uses android:roundIcon.
# OneXConsole's round icon is the Android Studio robot. The candy artwork is
# android:icon (res/mn.jpg). This copies that icon resource id onto roundIcon,
# zipaligns, and signs with a local key. OneXPlayer's certificate is not
# available, so the installed copy must be replaced when the signature differs.
#
# The APK is not in this repo. Pass the OneXConsole.apk you pulled from the
# device or from your own backup.
#
# Usage:
#   scripts/fix-sugar-console-icon.sh /path/to/OneXConsole.apk
#   scripts/fix-sugar-console-icon.sh --no-install /path/to/OneXConsole.apk

set -euo pipefail

install=1
apk=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-install) install=0; shift ;;
    -h|--help)
      sed -n '2,16p' "$0"
      exit 0
      ;;
    --) shift; break ;;
    -*) echo "Unknown option: $1" >&2; exit 2 ;;
    *) apk="$1"; shift ;;
  esac
done

if [[ -z "${apk}" || ! -f "${apk}" ]]; then
  echo "Pass the path to OneXConsole.apk." >&2
  exit 2
fi

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi

sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-${HOME}/Android/Sdk}}"
if [[ ! -d "${sdk}/build-tools" ]]; then
  echo "Android build-tools not found under ${sdk}. Set ANDROID_HOME." >&2
  exit 1
fi
bt="$(find "${sdk}/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)"
zipalign="${bt}/zipalign"
apksigner="${bt}/apksigner"
aapt="${bt}/aapt"
for tool in "${zipalign}" "${apksigner}" "${aapt}"; do
  if [[ ! -x "${tool}" ]]; then
    echo "Missing ${tool}." >&2
    exit 1
  fi
done

data_dir="${XDG_DATA_HOME:-${HOME}/.local/share}/onexplayer-sugar-1"
# Key material must never be readable by other users on the machine.
umask 077
mkdir -p "${data_dir}"
chmod 700 "${data_dir}"
keystore="${data_dir}/onexconsole.keystore"
out="${data_dir}/OneXConsole-candy-icon.apk"
passfile="${data_dir}/onexconsole.keystore.pass"
alias=sugar

# A per-installation password, kept out of the source and out of the
# process list. An existing keystore made by an earlier version of this
# script keeps working: its password is adopted into the file once.
if [[ ! -f "${passfile}" ]]; then
  if [[ -f "${keystore}" ]] && \
     keytool -list -keystore "${keystore}" -storepass sugaricon >/dev/null 2>&1; then
    printf "sugaricon" >"${passfile}"
    echo "Adopted the existing keystore password into ${passfile}."
  else
    head -c 32 /dev/urandom | od -An -tx1 | tr -d " \n" >"${passfile}"
  fi
  chmod 600 "${passfile}"
fi
storepass="$(cat "${passfile}")"

if [[ ! -f "${keystore}" ]]; then
  keytool -genkeypair -keystore "${keystore}" \
    -storepass "${storepass}" -keypass "${storepass}" -alias "${alias}" \
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Sugar Icon" >/dev/null
  chmod 600 "${keystore}"
  echo "Created ${keystore}. Keep it if you reinstall later; a new key needs an uninstall."
fi

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT

python3 - "${apk}" "${workdir}/patched.apk" <<'PY'
import struct, sys, zipfile

src, dst = sys.argv[1], sys.argv[2]

def pool_strings(data):
    typ, hs, size, count, _styles, flags, strings_start, _styles_start = struct.unpack_from("<HHIIIIII", data, 8)
    if typ != 0x0001:
        raise SystemExit("AndroidManifest.xml has no string pool")
    offsets = [struct.unpack_from("<I", data, 8 + hs + 4 * i)[0] for i in range(count)]
    base = 8 + strings_start
    utf8 = bool(flags & (1 << 8))
    out = []
    for off in offsets:
        p = base + off
        if utf8:
            def uleb(p):
                n = data[p]
                if n & 0x80:
                    return ((n & 0x7F) << 8) | data[p + 1], 2
                return n, 1
            _, k = uleb(p)
            blen, k2 = uleb(p + k)
            start = p + k + k2
            out.append(data[start:start + blen].decode("utf-8", "replace"))
        else:
            n = struct.unpack_from("<H", data, p)[0]
            p2 = p + 2
            if n & 0x8000:
                n = ((n & 0x7FFF) << 16) | struct.unpack_from("<H", data, p2)[0]
                p2 += 2
            out.append(data[p2:p2 + n * 2].decode("utf-16le", "replace"))
    return size, out

def patch(manifest):
    pool_size, strings = pool_strings(manifest)
    pos = 8 + pool_size
    end = len(manifest)
    while pos + 8 <= end:
        ctype, _header, csize = struct.unpack_from("<HHI", manifest, pos)
        if csize < 8 or pos + csize > end:
            break
        if ctype == 0x0102:
            _ns, name_i, astart, asize, acount, *_rest = struct.unpack_from("<IIHHHHHH", manifest, pos + 16)
            if name_i < len(strings) and strings[name_i] == "application":
                abase = pos + 16 + astart
                icon = round_icon = None
                for n in range(acount):
                    a = abase + n * asize
                    _ans, aname, _raw, _vsize, _vres0, vtype, vdata = struct.unpack_from("<IIIHBBI", manifest, a)
                    attr = strings[aname] if aname < len(strings) else ""
                    if attr == "icon" and vtype == 0x01:
                        icon = (a + 16, vdata)
                    elif attr == "roundIcon" and vtype == 0x01:
                        round_icon = (a + 16, vdata)
                if icon is None or round_icon is None:
                    raise SystemExit("application icon or roundIcon is missing")
                if icon[1] == round_icon[1]:
                    print(f"roundIcon already matches icon 0x{icon[1]:08x}")
                    return bytes(manifest)
                manifest[round_icon[0]:round_icon[0] + 4] = struct.pack("<I", icon[1])
                print(f"roundIcon 0x{round_icon[1]:08x} -> 0x{icon[1]:08x}")
                return bytes(manifest)
        pos += csize
    raise SystemExit("application element not found")

with zipfile.ZipFile(src) as zin:
    manifest = bytearray(zin.read("AndroidManifest.xml"))
    manifest = patch(manifest)
    with zipfile.ZipFile(dst, "w") as zout:
        for item in zin.infolist():
            name = item.filename
            if name.startswith("META-INF/") and name.rsplit(".", 1)[-1] in ("SF", "RSA", "DSA", "EC", "MF"):
                continue
            data = bytes(manifest) if name == "AndroidManifest.xml" else zin.read(name)
            info = zipfile.ZipInfo(filename=name, date_time=item.date_time)
            info.compress_type = item.compress_type
            info.external_attr = item.external_attr
            info.create_system = item.create_system
            zout.writestr(info, data)
PY

"${zipalign}" -p -f 4 "${workdir}/patched.apk" "${workdir}/aligned.apk"
"${apksigner}" sign --ks "${keystore}" --ks-pass "file:${passfile}" \
  --key-pass "file:${passfile}" --ks-key-alias "${alias}" \
  --out "${out}" "${workdir}/aligned.apk"
"${apksigner}" verify "${out}" >/dev/null
echo "Signed ${out}"
"${aapt}" dump xmltree "${out}" AndroidManifest.xml | awk '
  /E: application/,/E: activity/ { if ($0 ~ /icon|roundIcon/) print }
'

if [[ "${install}" -eq 0 ]]; then
  echo "Skipping install."
  exit 0
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Signed APK is ${out}." >&2
  exit 1
fi

set +e
install_log="$("${ADB}" install -r -g "${out}" 2>&1)"
install_status=$?
set -e
printf '%s\n' "${install_log}"
if [[ "${install_status}" -ne 0 ]] && grep -q INSTALL_FAILED_UPDATE_INCOMPATIBLE <<< "${install_log}"; then
  echo "Installed Sugar Console is signed with a different key. Replacing it."
  "${ADB}" uninstall com.oxp.onexconsole
  "${ADB}" install -r -g "${out}"
elif [[ "${install_status}" -ne 0 ]]; then
  exit "${install_status}"
fi
echo "Sugar Console is installed with the candy icon."
