#!/usr/bin/env bash
# Make Sugar Console survive this Android 17 image.
#
# Sugar Console is a stock Android 14 system app. Installed as a user app it
# dies on open, because two of the calls it makes are refused:
#
#   W1/b.c()  getForegroundAppPackageName5
#             IActivityManager.getFocusedRootTaskInfo() is a blocked non-SDK
#             call for a domain=app install, and even unblocked it needs
#             MANAGE_ACTIVITY_TASKS, which is signature|recents on this image.
#             The method caught only RemoteException and its handler rethrew
#             as RuntimeException, so the SecurityException killed the process.
#
#   FloatingWindowService.q()  handlePerformanceMode
#             PowerManager.setPowerSaveModeEnabled() needs DEVICE_POWER.
#
# Both are replaced with graceful degradation: the foreground package name
# comes back empty, and power save mode is left alone. The callers already
# handle an empty package name.
#
# The APK is not in this repo. Pass the OneXConsole.apk you pulled from the
# device or from your own backup. apktool and Android build-tools are needed.
#
# Usage:
#   scripts/patch-sugar-console-crash.sh /path/to/OneXConsole.apk
#   scripts/patch-sugar-console-crash.sh --no-install /path/to/OneXConsole.apk
#
# Set APKTOOL to an apktool jar, or have apktool on PATH.

set -euo pipefail

install=1
apk=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-install) install=0; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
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

apktool_cmd=()
if [[ -n "${APKTOOL:-}" ]]; then
  apktool_cmd=(java -jar "${APKTOOL}")
elif command -v apktool >/dev/null 2>&1; then
  apktool_cmd=(apktool)
else
  echo "apktool not found. Set APKTOOL=/path/to/apktool.jar or put apktool on PATH." >&2
  exit 1
fi

sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-${HOME}/Android/Sdk}}"
if [[ ! -d "${sdk}/build-tools" ]]; then
  echo "Android build-tools not found under ${sdk}. Set ANDROID_HOME." >&2
  exit 1
fi
bt="$(find "${sdk}/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)"
zipalign="${bt}/zipalign"
apksigner="${bt}/apksigner"
for tool in "${zipalign}" "${apksigner}"; do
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
out="${data_dir}/OneXConsole-patched.apk"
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
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Sugar Console" >/dev/null
  chmod 600 "${keystore}"
  echo "Created ${keystore}. Keep it if you reinstall later; a new key needs an uninstall."
fi

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir}"' EXIT

decode() {
  "${apktool_cmd[@]}" d -f -o "${workdir}/decoded" "${apk}" >"${workdir}/decode.log" 2>&1
}

# apktool needs this image's framework to decode resources. Try without it
# first so an already-cached framework costs nothing.
if ! decode; then
  if [[ -n "${ADB}" ]] && "${ADB}" get-state >/dev/null 2>&1; then
    echo "Decode failed, installing this device's framework and retrying."
    "${ADB}" pull /system/framework/framework-res.apk "${workdir}/framework-res.apk" >/dev/null
    "${apktool_cmd[@]}" if "${workdir}/framework-res.apk" >/dev/null
    decode || { cat "${workdir}/decode.log" >&2; exit 1; }
  else
    cat "${workdir}/decode.log" >&2
    exit 1
  fi
fi

python3 -I - "${workdir}/decoded" <<'PY'
import pathlib, sys

root = pathlib.Path(sys.argv[1])


def patch(rel, old, new, label):
    path = root / rel
    text = path.read_text()
    if new in text:
        print(f"{label}: already applied")
        return
    if old not in text:
        raise SystemExit(f"{label}: pattern not found in {rel}")
    path.write_text(text.replace(old, new, 1))
    print(f"{label}: patched")


patch(
    "smali/W1/b.smali",
    "    :catch_0\n    move-exception v0\n\n    goto :goto_0\n",
    '    :catch_0\n    move-exception v0\n\n    const-string v0, ""\n\n    return-object v0\n',
    "foreground detection handler",
)
patch(
    "smali/W1/b.smali",
    ".catch Landroid/os/RemoteException; {:try_start_0 .. :try_end_0} :catch_0",
    ".catch Ljava/lang/Throwable; {:try_start_0 .. :try_end_0} :catch_0",
    "foreground detection catch type",
)

power = root / "smali/com/oxp/onexconsole/FloatingWindowService.smali"
text = power.read_text()
old = (
    "    invoke-virtual {p1, v0}, Landroid/os/PowerManager;->setPowerSaveModeEnabled(Z)Z\n"
    "\n"
    "    move-result p1\n"
)
new = "    const/4 p1, 0x0\n"
if new in text and old not in text:
    print("power save mode: already applied")
else:
    count = text.count(old)
    if count == 0:
        raise SystemExit("power save mode: pattern not found in FloatingWindowService.smali")
    power.write_text(text.replace(old, new))
    print(f"power save mode: replaced {count} call site(s)")
PY

"${apktool_cmd[@]}" b -f -o "${workdir}/patched.apk" "${workdir}/decoded" >"${workdir}/build.log" 2>&1 \
  || { cat "${workdir}/build.log" >&2; exit 1; }

"${zipalign}" -p -f 4 "${workdir}/patched.apk" "${workdir}/aligned.apk"
"${apksigner}" sign --ks "${keystore}" --ks-pass "file:${passfile}" \
  --key-pass "file:${passfile}" --ks-key-alias "${alias}" \
  --out "${out}" "${workdir}/aligned.apk"
"${apksigner}" verify "${out}" >/dev/null
echo "Signed ${out}"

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

cat <<EOF

Sugar Console is installed and patched. Two things are still needed:

  scripts/stop-sugar-console-crash.sh          disables MonitorService, whose
                                               monitorInput() call is gone
                                               from Android 17
  scripts/enable-sugar-console-selinux.sh      lets the app read and write the
                                               fan, bypass, and gamepad nodes

Open the app and tap OK on the USB prompt to enable the Light tab.
EOF
