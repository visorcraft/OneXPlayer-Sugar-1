#!/usr/bin/env bash
# Keep 3-button navigation on the bottom, and let the stock launcher rotate.
#
# This GSI is sw540dp, so the framework treats it as a phone:
# config_navBarCanMove is true and 3-button navigation sits on the left or
# right in landscape. Quickstep also requests NOSENSOR because
# config_allowRotation is false, and config_allowAllRotations is false so
# upside-down portrait is rejected.
#
# A fabricated overlay works until the next reboot and then disappears.
# This builds two static overlays and installs them as a Magisk module, which
# mounts them on /system/product/overlay before system_server starts. Root is
# required. Reboot after it runs; the running window manager keeps the old
# values until then.
#
# Usage:
#   scripts/fix-display-overlays.sh
#   scripts/fix-display-overlays.sh --no-install
#   scripts/fix-display-overlays.sh --prebuilt ZIP
#   scripts/fix-display-overlays.sh --build-zip OUT.zip
#   scripts/fix-display-overlays.sh --rebuild

set -euo pipefail

die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }

install=1
prebuilt=""
build_zip=""
rebuild=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-install) install=0; shift ;;
    --prebuilt) prebuilt="${2:-}"; [[ -n "${prebuilt}" ]] || die "--prebuilt needs ZIP"; shift 2 ;;
    --build-zip) build_zip="${2:-}"; [[ -n "${build_zip}" ]] || die "--build-zip needs OUT.zip"; shift 2 ;;
    --rebuild) rebuild=1; shift ;;
    -h|--help)
      sed -n '2,22p' "$0"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -z "${build_zip}" || -z "${prebuilt}" ]] || die "--build-zip and --prebuilt cannot be used together"
[[ "${rebuild}" -eq 0 || -z "${prebuilt}" ]] || die "--rebuild and --prebuilt cannot be used together"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"
if [[ -f "${lock}" ]]; then
  # shellcheck source=../release/release.lock
  source "${lock}"
fi
display_overlays_zip="${display_overlays_zip:-}"
display_overlays_sha256="${display_overlays_sha256:-}"

if [[ -z "${build_zip}" && "${install}" -eq 1 && -z "${prebuilt}" && "${rebuild}" -eq 0 ]]; then
  if [[ -n "${OVERLAYS_ZIP:-}" ]]; then
    prebuilt="${OVERLAYS_ZIP}"
  elif [[ -n "${display_overlays_zip}" && -n "${display_overlays_sha256}" && \
          -f "${repo}/release/${display_overlays_zip}" ]]; then
    prebuilt="${repo}/release/${display_overlays_zip}"
  fi
fi

if [[ -n "${prebuilt}" ]]; then
  [[ -f "${prebuilt}" ]] || die "overlay zip ${prebuilt} is missing"
  if [[ -n "${display_overlays_sha256}" ]]; then
    got="$(sha256sum "${prebuilt}" | cut -d' ' -f1)"
    [[ "${got}" == "${display_overlays_sha256}" ]] || \
      die "${prebuilt}: sha256 ${got}, release.lock pins ${display_overlays_sha256}"
    echo "Verified $(basename "${prebuilt}") against release.lock"
  fi
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

if [[ -n "${prebuilt}" ]]; then
  python3 - "${prebuilt}" "${work}" <<'PY'
import pathlib
import sys
import zipfile

archive, output = sys.argv[1:]
required = ("SugarNavbarBottom.apk", "SugarLauncherRotation.apk")
try:
    with zipfile.ZipFile(archive) as zf:
        names = zf.namelist()
        missing = [name for name in required if name not in names]
        if missing:
            raise SystemExit(f"STOPPED: {archive} does not contain {', '.join(missing)}")
        for name in required:
            if names.count(name) != 1 or zf.getinfo(name).is_dir():
                raise SystemExit(f"STOPPED: {archive} has an invalid {name} entry")
            with zf.open(name) as src, open(pathlib.Path(output) / name, "wb") as dst:
                dst.write(src.read())
except (OSError, zipfile.BadZipFile) as exc:
    raise SystemExit(f"STOPPED: cannot read overlay zip {archive}: {exc}") from exc
PY
  echo "Extracted SugarNavbarBottom.apk and SugarLauncherRotation.apk from ${prebuilt}"
else
  bt="${ANDROID_BUILD_TOOLS:-${HOME}/Android/Sdk/build-tools/36.0.0}"
  sdk="${ANDROID_HOME:-${HOME}/Android/Sdk}"
  jar=""
  for cand in "${sdk}/platforms/android-37.2/android.jar" \
              "${sdk}/platforms/android-37.0/android.jar" \
              "${sdk}/platforms/android-36/android.jar"; do
    if [[ -f "${cand}" ]]; then
      jar="${cand}"
      break
    fi
  done
  if [[ ! -x "${bt}/aapt" || ! -x "${bt}/zipalign" || ! -x "${bt}/apksigner" || -z "${jar}" ]]; then
    die "Need aapt, zipalign, apksigner, and an android.jar. Build a zip with --build-zip or pass --prebuilt ZIP."
  fi

  ks="${HOME}/.local/share/onexplayer-sugar-1/overlay.keystore"
  mkdir -p "$(dirname "${ks}")"
  if [[ ! -f "${ks}" ]]; then
    keytool -genkeypair -keystore "${ks}" -alias overlay -keyalg RSA -keysize 2048 \
      -validity 10000 -storepass overlaykey -keypass overlaykey \
      -dname "CN=Sugar Overlay" >/dev/null
  fi

  build_overlay() {
    local name="$1" package="$2" target="$3" resxml="$4" out="$5"
    mkdir -p "${work}/${name}/res/values"
    printf '%s\n' "${resxml}" > "${work}/${name}/res/values/config.xml"
    cat > "${work}/${name}/AndroidManifest.xml" << EOF
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="${package}"
    android:versionCode="1"
    android:versionName="1">
    <uses-sdk android:minSdkVersion="37" android:targetSdkVersion="37"/>
    <overlay android:targetPackage="${target}" android:isStatic="true" android:priority="200"/>
    <application android:hasCode="false"/>
</manifest>
EOF
    "${bt}/aapt" package -f -M "${work}/${name}/AndroidManifest.xml" \
      -S "${work}/${name}/res" -I "${jar}" -F "${work}/${name}-unsigned.apk"
    "${bt}/zipalign" -f -p 4 "${work}/${name}-unsigned.apk" "${work}/${name}-aligned.apk"
    "${bt}/apksigner" sign --ks "${ks}" --ks-pass pass:overlaykey --key-pass pass:overlaykey \
      --ks-key-alias overlay --out "${out}" "${work}/${name}-aligned.apk"
  }

  build_overlay navbar local.onexsugar.navbar android \
  '<resources>
      <bool name="config_navBarCanMove">false</bool>
      <bool name="config_allowAllRotations">true</bool>
  </resources>' \
    "${work}/SugarNavbarBottom.apk"

  build_overlay launcher local.onexsugar.launcherrotation com.android.launcher3 \
  '<resources>
      <bool name="config_allowRotation">true</bool>
  </resources>' \
    "${work}/SugarLauncherRotation.apk"

  echo "Built ${work}/SugarNavbarBottom.apk and SugarLauncherRotation.apk"
fi

if [[ -n "${build_zip}" ]]; then
  python3 - "${work}" "${build_zip}" <<'PY'
import pathlib
import sys
import zipfile

work, output = sys.argv[1:]
with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for name in ("SugarNavbarBottom.apk", "SugarLauncherRotation.apk"):
        info = zipfile.ZipInfo(name, date_time=(2026, 12, 11, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.create_system = 3
        info.external_attr = 0o100644 << 16
        zf.writestr(info, (pathlib.Path(work) / name).read_bytes())
PY
  echo "Overlay zip: ${build_zip}"
  echo "SHA-256: $(sha256sum "${build_zip}" | cut -d' ' -f1)"
  exit 0
fi

if [[ "${install}" -eq 0 ]]; then
  cp "${work}/SugarNavbarBottom.apk" "${work}/SugarLauncherRotation.apk" .
  echo "Left both APKs in the current directory."
  exit 0
fi

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  die "adb not found. Set ADB= or install platform-tools."
fi

mod=/data/adb/modules/sugar-display
stage=/data/adb/sugar-display-stage

# Root creates the staging directory and every file in it. /data/local/tmp is
# writable by the shell user, so an APK pushed there could be swapped between
# the push and the copy root makes of it, and this module is mounted at boot.
"${ADB}" shell "su -c 'rm -rf ${stage} && mkdir -p ${stage} && chmod 700 ${stage}'"
"${ADB}" shell "su -c 'cat > ${stage}/SugarNavbarBottom.apk'" < "${work}/SugarNavbarBottom.apk"
"${ADB}" shell "su -c 'cat > ${stage}/SugarLauncherRotation.apk'" < "${work}/SugarLauncherRotation.apk"
"${ADB}" shell "su -c 'cat > ${stage}/module.prop'" << 'EOF'
id=sugar-display
name=Sugar display
version=1
versionCode=1
author=onexplayer-sugar-1
description=Bottom 3-button navigation and stock-launcher rotation.
EOF

# Prove the staged bytes are the ones selected before root installs them.
want_nav="$(sha256sum "${work}/SugarNavbarBottom.apk" | cut -d' ' -f1)"
want_rot="$(sha256sum "${work}/SugarLauncherRotation.apk" | cut -d' ' -f1)"
got_nav="$("${ADB}" shell "su -c 'sha256sum ${stage}/SugarNavbarBottom.apk'" | cut -d' ' -f1 | tr -d '\r')"
got_rot="$("${ADB}" shell "su -c 'sha256sum ${stage}/SugarLauncherRotation.apk'" | cut -d' ' -f1 | tr -d '\r')"
if [[ "${got_nav}" != "${want_nav}" || "${got_rot}" != "${want_rot}" ]]; then
  echo "Staged overlays do not match the selected APKs; not installing." >&2
  "${ADB}" shell "su -c 'rm -rf ${stage}'" >/dev/null 2>&1 || true
  exit 1
fi

# One root command. A redirect or && outside the quotes runs as the shell user
# and cannot write /data/adb. Existing module files, including the patched
# Launcher3QuickStep.odex, are preserved.
"${ADB}" shell "su -c 'mkdir -p ${mod}/system/product/overlay && cp ${stage}/SugarNavbarBottom.apk ${mod}/system/product/overlay/SugarNavbarBottom.apk && cp ${stage}/SugarLauncherRotation.apk ${mod}/system/product/overlay/SugarLauncherRotation.apk && chmod 644 ${mod}/system/product/overlay/SugarNavbarBottom.apk ${mod}/system/product/overlay/SugarLauncherRotation.apk && cp ${stage}/module.prop ${mod}/module.prop && chmod 644 ${mod}/module.prop && rm -rf ${stage} && ls -l ${mod}/system/product/overlay ${mod}/module.prop'"
echo "Module sugar-display is installed. Reboot so system_server reads the overlays."
