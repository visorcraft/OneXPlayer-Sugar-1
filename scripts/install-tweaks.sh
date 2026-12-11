#!/usr/bin/env bash
# Everything this project changes on a booted Sugar 1, in the order that is
# safe to change it.
#
# The thermal guard goes first and is verified before anything else runs: it
# is the only overtemperature protection on this image, and a silent failure
# to start it is the worst outcome this script can produce. The display and
# launcher fixes come next, then the Adreno pair, then the Toolbox, then
# Ghost Galleon (installed and set as the default Home launcher), and finally
# systemless Widevine L3 DRM.
#
# Nothing here flashes a partition. The base image is
# scripts/flash-lineage.sh; root has to exist already, which means Magisk
# patched this unit's own stock init_boot and it was written to init_boot_b.
#
# Usage:
#   scripts/install-tweaks.sh                 apply everything
#   scripts/install-tweaks.sh --check         report state, change nothing
#   scripts/install-tweaks.sh --dry-run       print the plan, change nothing
#   scripts/install-tweaks.sh --no-gpu        skip the Adreno pair
#   scripts/install-tweaks.sh --no-launcher   skip Ghost Galleon launcher
#   scripts/install-tweaks.sh --no-widevine   skip Widevine L3 DRM
#   scripts/install-tweaks.sh --skip-fixes    do not run the display fixes
#   scripts/install-tweaks.sh --toolbox-helper ZIP --toolbox-apk APK
#   scripts/install-tweaks.sh --launcher-apk APK
#   scripts/install-tweaks.sh --widevine-apex FILE
#   scripts/install-tweaks.sh --cache-dir DIR
#
# --check is the post-reboot verification: both panels, the fan, and the
# guard. Run it after every reboot that followed a change.

# shellcheck disable=SC2154  # every pinned value below is assigned by release/release.lock
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"
releasedir="${repo}/release"

mode=apply
gpu=1
fixes=1
launcher=1
widevine=1
helper_zip=""
apk=""
launcher_apk=""
widevine_apex=""
cache_dir=""
helper_explicit=0
apk_explicit=0
launcher_explicit=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) mode=check; shift ;;
    --dry-run) mode=dry; shift ;;
    --no-gpu) gpu=0; shift ;;
    --no-launcher) launcher=0; shift ;;
    --no-widevine) widevine=0; shift ;;
    --skip-fixes) fixes=0; shift ;;
    --toolbox-helper) helper_zip="${2:-}"; helper_explicit=1; shift 2 ;;
    --toolbox-apk) apk="${2:-}"; apk_explicit=1; shift 2 ;;
    --launcher-apk) launcher_apk="${2:-}"; launcher_explicit=1; shift 2 ;;
    --widevine-apex) widevine_apex="${2:-}"; shift 2 ;;
    --cache-dir) cache_dir="${2:-}"; shift 2 ;;
    --release-dir) releasedir="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }

[[ -f "${lock}" ]] || die "missing ${lock}"
# shellcheck source=../release/release.lock
source "${lock}"
for key in lineage_display_id slot magisk_version_code guard_version guard_version_code \
           gpu_opengl_zip gpu_opengl_sha256 gpu_vulkan_zip gpu_vulkan_sha256; do
  [[ -n "${!key:-}" ]] || die "${lock} does not pin ${key}"
done

display_overlays_zip="${display_overlays_zip:-}"
display_overlays_sha256="${display_overlays_sha256:-}"
if [[ -n "${display_overlays_zip}" || -n "${display_overlays_sha256}" ]]; then
  [[ -n "${display_overlays_zip}" && -n "${display_overlays_sha256}" ]] || \
    die "release.lock must pin both display_overlays_zip and display_overlays_sha256"
fi
if [[ "${helper_explicit}" -eq 0 && -n "${toolbox_helper_module_zip:-}" && -n "${toolbox_helper_module_sha256:-}" ]]; then
  helper_zip="${releasedir}/${toolbox_helper_module_zip}"
fi
if [[ "${apk_explicit}" -eq 0 && -n "${toolbox_apk_zip:-}" && -n "${toolbox_apk_sha256:-}" ]]; then
  apk="${releasedir}/${toolbox_apk_zip}"
fi
if [[ "${launcher_explicit}" -eq 0 && -n "${launcher_apk_zip:-}" && -n "${launcher_apk_sha256:-}" ]]; then
  launcher_apk="${releasedir}/${launcher_apk_zip}"
fi

ADB="${ADB:-$(command -v adb || true)}"
[[ -n "${ADB}" ]] || die "adb not found. Set ADB= or install platform-tools."

serial=""
as_root() { "${ADB}" -s "${serial}" shell "su -c '$*'" 2>/dev/null | tr -d '\r'; }
sh_() { "${ADB}" -s "${serial}" shell "$*" 2>/dev/null | tr -d '\r'; }

require_device() {
  local -a list
  mapfile -t list < <("${ADB}" devices | awk 'NR>1 && $2=="device" {print $1}')
  [[ "${#list[@]}" -eq 1 ]] || die "expected exactly one adb device, found ${#list[@]}"
  serial="${list[0]}"
}

require_root() {
  local id
  id="$("${ADB}" -s "${serial}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
  [[ "${id}" == *"uid=0(root)"* ]] || \
    die "the shell is not root. Grant com.android.shell in Magisk Superuser, then run this again."
}

require_profile() {
  local display suffix magisk
  display="$(sh_ getprop ro.build.display.id)"
  suffix="$(sh_ getprop ro.boot.slot_suffix)"
  magisk="$(as_root 'magisk -V' || true)"
  [[ "${display}" == "${lineage_display_id}" ]] || \
    die "the running build is '${display}'; this release was measured on '${lineage_display_id}'"
  [[ "${suffix}" == "_${slot}" ]] || die "the running slot is '${suffix:-unknown}', expected _${slot}"
  [[ "${magisk}" =~ ^[0-9]+$ ]] || die "Magisk did not answer 'magisk -V'. Root is not installed the way this release expects."
  if [[ "${magisk}" -lt "${magisk_version_code}" ]]; then
    die "Magisk is ${magisk}; this release was tested on ${magisk_version_code} or newer"
  fi
  say "device: ${display}, slot ${suffix}, Magisk ${magisk}"
}

# Both panels, from the live display state rather than from a screenshot.
panels_report() {
  local dump ports devices on
  dump="$(sh_ dumpsys display)"
  ports="$(printf '%s\n' "${dump}" | grep -o 'physicalPort=13[12]' | sort -u | tr '\n' ' ')"
  devices="$(printf '%s\n' "${dump}" | grep -c 'DisplayDeviceInfo{' || true)"
  on="$(printf '%s\n' "${dump}" | grep -c 'state ON, committedState ON' || true)"
  if [[ "${ports}" == *"physicalPort=131"* && "${ports}" == *"physicalPort=132"* && "${devices}" -ge 2 && "${on}" -ge "${devices}" ]]; then
    say "panels   both on (${ports}; ${devices} displays, all committed ON)"
    return 0
  fi
  say "panels   NOT both on (ports: ${ports:-none}; ${devices} displays, ${on} committed ON)"
  return 1
}

fan_report() {
  local reading state rpm
  reading="$(as_root 'fan=/sys/class/hwmon/hwmon0; for h in /sys/class/hwmon/hwmon*; do name=$(cat "$h/name" 2>/dev/null) || continue; [ "$name" = pwmfan ] || continue; [ -f "$h/fan1_state" ] || continue; fan=$h; break; done; printf "%s %s\n" "$(cat "$fan/fan1_state" 2>/dev/null)" "$(cat "$fan/fan1_input" 2>/dev/null)"' || true)"
  read -r state rpm <<< "${reading}"
  say "fan      duty ${state:-unknown}, ${rpm:-unknown} rpm"
}

guard_report() {
  local out
  out="$("${here}/install-thermal-guard.sh" --check 2>&1 || true)"
  printf '%s\n' "${out}" | sed 's/^/guard    /'
  grep -q 'daemon   running' <<<"${out}" || return 1
}

module_present() {
  as_root "test -d /data/adb/modules/$1 || test -d /data/adb/modules_update/$1" >/dev/null 2>&1
}

stage_as_root() {
  local src="$1" name="$2" dir=/data/adb/sugar-release-stage
  as_root "rm -rf ${dir} && mkdir -p ${dir} && chmod 700 ${dir}" >/dev/null
  "${ADB}" -s "${serial}" shell "su -c 'cat > ${dir}/${name}'" < "${src}"
  printf '%s' "${dir}/${name}"
}

verify_digest() {
  local file="$1" want="$2" got
  [[ -f "${file}" ]] || die "${file} is missing"
  got="$(sha256sum "${file}" | cut -d' ' -f1)"
  [[ "${got}" == "${want}" ]] || die "${file}: sha256 ${got}, release.lock pins ${want}"
  say "verified $(basename "${file}")"
}

verify_apk_cert() {
  local file="$1" want="${2,,}" got="" out="" tool="" certdir=""
  local -a signers=()

  if command -v apksigner >/dev/null 2>&1; then
    signers+=("$(command -v apksigner)")
  fi
  if [[ -n "${ANDROID_BUILD_TOOLS:-}" && -x "${ANDROID_BUILD_TOOLS}/apksigner" ]]; then
    signers+=("${ANDROID_BUILD_TOOLS}/apksigner")
  else
    for tool in "${ANDROID_HOME:-${HOME}/Android/Sdk}"/build-tools/*/apksigner; do
      [[ -x "${tool}" ]] && signers+=("${tool}")
    done
  fi

  for tool in "${signers[@]}"; do
    if out="$("${tool}" verify --print-certs "${file}" 2>&1)"; then
      got="$(sed -n 's/^Signer #1 certificate SHA-256 digest:[[:space:]]*//p' <<< "${out}" | tr 'A-F' 'a-f')"
      got="${got%%$'\n'*}"
      [[ -z "${got}" ]] || break
    fi
  done

  if [[ -z "${got}" ]] && command -v keytool >/dev/null 2>&1; then
    if out="$(keytool -printcert -jarfile "${file}" 2>&1)"; then
      got="$(sed -n 's/^[[:space:]]*SHA256:[[:space:]]*//p' <<< "${out}" | tr -d ':' | tr 'A-F' 'a-f')"
      got="${got%%$'\n'*}"
      got="${got//[[:space:]]/}"
    fi
  fi

  if [[ -z "${got}" ]] && command -v openssl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    certdir="$(mktemp -d)"
    if python3 - "${file}" "${certdir}" <<'PY'
import pathlib
import sys
import zipfile

apk, output = sys.argv[1:]
try:
    with zipfile.ZipFile(apk) as zf:
        names = sorted(
            name for name in zf.namelist()
            if name.upper().startswith("META-INF/")
            and name.upper().endswith(".RSA")
            and "/" not in name[len("META-INF/"):]
        )
        if not names:
            raise SystemExit(1)
        (pathlib.Path(output) / "signer.rsa").write_bytes(zf.read(names[0]))
except (OSError, zipfile.BadZipFile):
    raise SystemExit(1)
PY
    then
      if openssl pkcs7 -inform DER -in "${certdir}/signer.rsa" -print_certs \
           -out "${certdir}/certs.pem" >/dev/null 2>&1 && \
         openssl x509 -in "${certdir}/certs.pem" -outform DER \
           -out "${certdir}/signer.der" >/dev/null 2>&1; then
        got="$(sha256sum "${certdir}/signer.der" | cut -d' ' -f1)"
      fi
    fi
    rm -rf "${certdir}"
  fi

  if [[ -z "${got}" ]] && command -v python3 >/dev/null 2>&1; then
    got="$(python3 - "${file}" <<'PY' 2>/dev/null || true
import hashlib
import os
import struct
import sys

def read_lp(buf, off):
    if off + 4 > len(buf):
        return None, off
    ln = struct.unpack_from("<I", buf, off)[0]
    if off + 4 + ln > len(buf):
        return None, off
    return buf[off + 4 : off + 4 + ln], off + 4 + ln

apk = sys.argv[1]
try:
    size = os.path.getsize(apk)
    with open(apk, "rb") as f:
        tail_len = min(size, 65535 + 22)
        f.seek(size - tail_len)
        tail = f.read(tail_len)
        eocd = tail.rfind(b"PK\x05\x06")
        if eocd < 0 or eocd + 22 > len(tail):
            raise SystemExit(1)
        cd_offset = struct.unpack_from("<I", tail, eocd + 16)[0]
        if cd_offset < 32 or cd_offset > size:
            raise SystemExit(1)
        f.seek(cd_offset - 24)
        footer = f.read(24)
        if len(footer) != 24 or footer[8:] != b"APK Sig Block 42":
            raise SystemExit(1)
        block_size = struct.unpack_from("<Q", footer, 0)[0]
        block_start = cd_offset - block_size - 8
        if block_start < 0 or block_size > 16 * 1024 * 1024:
            raise SystemExit(1)
        f.seek(block_start)
        block = f.read(block_size + 8)
        if len(block) != block_size + 8 or struct.unpack_from("<Q", block, 0)[0] != block_size:
            raise SystemExit(1)
        pos, end = 8, len(block) - 24
        blocks = {}
        while pos + 12 <= end:
            pair_len = struct.unpack_from("<Q", block, pos)[0]
            if pair_len < 4 or pos + 8 + pair_len > end:
                break
            pair_id = struct.unpack_from("<I", block, pos + 8)[0]
            blocks[pair_id] = block[pos + 12 : pos + 8 + pair_len]
            pos += 8 + pair_len
        for bid in (0x7109871A, 0xF05368C0):
            raw = blocks.get(bid)
            if not raw or len(raw) < 12:
                continue
            signers, _ = read_lp(raw, 0)
            if not signers:
                continue
            signer, _ = read_lp(signers, 0)
            if not signer:
                continue
            signed_data, _ = read_lp(signer, 0)
            if not signed_data:
                continue
            _, off = read_lp(signed_data, 0)
            certs, _ = read_lp(signed_data, off)
            if not certs:
                continue
            cert, _ = read_lp(certs, 0)
            if cert:
                print(hashlib.sha256(cert).hexdigest())
                raise SystemExit(0)
except OSError:
    raise SystemExit(1)
raise SystemExit(1)
PY
)"
  fi

  if [[ -z "${got}" ]]; then
    say "WARNING: no apksigner, keytool, openssl, or APK v2/v3 signature block check could read $(basename "${file}"). Its full-file SHA-256 already matched release.lock, but certificate pin ${want} was not independently checked."
    return 0
  fi
  [[ "${got}" =~ ^[0-9a-f]{64}$ ]] || die "could not parse the signing certificate SHA-256 for ${file}"
  [[ "${got}" == "${want}" ]] || \
    die "${file}: signing certificate SHA-256 ${got}, release.lock pins ${want}"
  say "verified $(basename "${file}") signing certificate ${got}"
}

install_module_zip() {
  local zip="$1" id remote out
  id="$(unzip -p "${zip}" module.prop 2>/dev/null | sed -n 's/^id=//p' | head -n 1 | tr -d '\r')"
  [[ -n "${id}" ]] || die "$(basename "${zip}") has no id in module.prop, so it is not a Magisk module"
  remote="$(stage_as_root "${zip}" "$(basename "${zip}")")"
  out="$("${ADB}" -s "${serial}" shell "su -c 'magisk --install-module ${remote}'" 2>&1 | tr -d '\r' || true)"
  printf '%s\n' "${out}" | sed 's/^/  /'
  as_root "rm -rf /data/adb/sugar-release-stage" >/dev/null || true
  # Prove the module is staged rather than reading the installer's prose for
  # words like "failed": a module id under modules_update is the thing Magisk
  # activates on the next boot, and it is the only evidence that matters.
  module_present "${id}" || die "Magisk did not stage ${id} from $(basename "${zip}"). Nothing else was changed."
  say "staged ${id}"
}

do_check() {
  require_device
  require_root
  require_profile
  step "state"
  guard_report || say "guard    NOT running: this device has no overtemperature protection"
  fan_report
  panels_report || true
  say "keyboard $(sh_ settings get secure show_ime_with_hard_keyboard) (1 shows the soft keyboard with the gamepad attached)"
  say "navmode  $(sh_ settings get secure navigation_mode) (0 is the 3-button bar)"
  local m prop version pkg_dump app_version identity_manufacturer identity_model home_holder
  for m in sugar-thermal-guard sugar-device-identity adreno-xiaomi14 adreno-v886 sugar-toolbox-helper sugar-display sugar-widevine-l3; do
    if module_present "${m}"; then
      prop="$(as_root "if [ -f /data/adb/modules_update/${m}/module.prop ]; then cat /data/adb/modules_update/${m}/module.prop; elif [ -f /data/adb/modules/${m}/module.prop ]; then cat /data/adb/modules/${m}/module.prop; fi" || true)"
      version="$(sed -n 's/^version=//p' <<< "${prop}")"
      version="${version%%$'\n'*}"
      say "module   ${m} present${version:+ (version ${version})}"
    else
      say "module   ${m} absent"
    fi
  done
  if as_root 'service list | grep -Fq android.hardware.drm.IDrmFactory/widevine' >/dev/null 2>&1; then
    say "widevine L3 registered (android.hardware.drm.IDrmFactory/widevine)"
  else
    say "widevine NOT registered"
  fi
  identity_manufacturer="$(sh_ getprop ro.product.manufacturer)"
  identity_model="$(sh_ getprop ro.product.model)"
  say "identity ${identity_manufacturer} ${identity_model}"
  if sh_ pm path com.visorcraft.sugar1toolbox >/dev/null 2>&1; then
    pkg_dump="$(sh_ dumpsys package com.visorcraft.sugar1toolbox || true)"
    app_version="$(sed -n 's/^[[:space:]]*versionName=//p' <<< "${pkg_dump}")"
    app_version="${app_version%%$'\n'*}"
    say "app      com.visorcraft.sugar1toolbox installed${app_version:+ (versionName ${app_version})}"
  else
    say "app      com.visorcraft.sugar1toolbox not installed"
  fi
  if sh_ pm path com.visorcraft.ghostgalleon >/dev/null 2>&1; then
    pkg_dump="$(sh_ dumpsys package com.visorcraft.ghostgalleon || true)"
    app_version="$(sed -n 's/^[[:space:]]*versionName=//p' <<< "${pkg_dump}")"
    app_version="${app_version%%$'\n'*}"
    say "launcher com.visorcraft.ghostgalleon installed${app_version:+ (versionName ${app_version})}"
  else
    say "launcher com.visorcraft.ghostgalleon not installed"
  fi
  home_holder="$(sh_ cmd role get-role-holders --user 0 android.app.role.HOME || true)"
  home_holder="${home_holder%%$'\n'*}"
  say "home     ${home_holder:-unknown}"
}

do_apply() {
  require_device
  require_root
  require_profile

  # The guard first, and proven, before anything that could fail or reboot.
  step "thermal guard"
  local guard_version_here guard_code_here
  guard_version_here="$(sed -n 's/^version=//p' "${here}/thermal-guard/module.prop")"
  guard_code_here="$(sed -n 's/^versionCode=//p' "${here}/thermal-guard/module.prop")"
  [[ "${guard_version_here}" == "${guard_version}" && "${guard_code_here}" == "${guard_version_code}" ]] || \
    die "this checkout ships guard ${guard_version_here} (${guard_code_here}); release.lock pins ${guard_version} (${guard_version_code})"
  "${here}/install-thermal-guard.sh" || die "the guard installer failed. Nothing else was changed."
  if ! guard_report; then
    die "the guard is installed but not running. Stopping here: this device would have no overtemperature protection."
  fi

  if [[ "${fixes}" -eq 1 ]]; then
    step "display, keyboard and launcher fixes"
    local -a fix_args=()
    if [[ -n "${display_overlays_zip}" && -n "${display_overlays_sha256}" ]]; then
      verify_digest "${releasedir}/${display_overlays_zip}" "${display_overlays_sha256}"
      fix_args=(--overlays-zip "${releasedir}/${display_overlays_zip}")
    fi
    "${here}/apply-lineage-fixes.sh" "${fix_args[@]}" || \
      die "apply-lineage-fixes.sh failed. Fix that first, or pass --skip-fixes to continue without it."
  else
    say "skipping the display fixes (--skip-fixes)"
  fi

  if [[ "${gpu}" -eq 1 ]]; then
    step "Adreno pair"
    verify_digest "${releasedir}/${gpu_opengl_zip}" "${gpu_opengl_sha256}"
    verify_digest "${releasedir}/${gpu_vulkan_zip}" "${gpu_vulkan_sha256}"
    install_module_zip "${releasedir}/${gpu_opengl_zip}"
    install_module_zip "${releasedir}/${gpu_vulkan_zip}"
    say "both modules are staged and take effect on the next reboot."
  else
    say "skipping the Adreno pair (--no-gpu)"
  fi

  step "Toolbox"
  if [[ -z "${toolbox_helper_module_zip:-}" || -z "${toolbox_helper_module_sha256:-}" || \
        -z "${toolbox_apk_zip:-}" || -z "${toolbox_apk_sha256:-}" ]]; then
    say "release.lock pins no Toolbox artifacts, so nothing was installed."
    say "The Toolbox repo publishes no prebuilt helper module and no release-signed APK yet."
    say "Until it does, install it by hand from that repository (README.md there)."
  elif [[ -z "${helper_zip}" || -z "${apk}" ]]; then
    say "release.lock pins the Toolbox artifacts; pass --toolbox-helper ZIP and --toolbox-apk APK to install them."
  else
    local install_log install_status
    verify_digest "${helper_zip}" "${toolbox_helper_module_sha256}"
    verify_digest "${apk}" "${toolbox_apk_sha256}"
    if [[ -n "${toolbox_apk_cert_sha256:-}" ]]; then
      verify_apk_cert "${apk}" "${toolbox_apk_cert_sha256}"
    fi
    install_module_zip "${helper_zip}"
    set +e
    install_log="$("${ADB}" -s "${serial}" install -r "${apk}" 2>&1)"
    install_status=$?
    set -e
    printf '%s\n' "${install_log}"
    if [[ "${install_status}" -ne 0 ]] && grep -q INSTALL_FAILED_UPDATE_INCOMPATIBLE <<< "${install_log}"; then
      die "the installed Toolbox APK was signed with a different key (for example, a debug build). Run 'adb uninstall com.visorcraft.sugar1toolbox' first, then retry this installer. The app was not uninstalled automatically."
    elif [[ "${install_status}" -ne 0 ]]; then
      die "adb install of the Toolbox APK failed"
    fi
  fi

  if [[ "${launcher}" -eq 1 ]]; then
    step "Ghost Galleon launcher"
    if [[ -z "${launcher_apk_zip:-}" || -z "${launcher_apk_sha256:-}" ]]; then
      say "release.lock pins no Ghost Galleon APK, so the launcher was not changed."
    elif [[ -z "${launcher_apk}" ]]; then
      say "release.lock pins Ghost Galleon; pass --launcher-apk APK to install it."
    else
      local gg_log gg_status home_holders
      verify_digest "${launcher_apk}" "${launcher_apk_sha256}"
      if [[ -n "${launcher_apk_cert_sha256:-}" ]]; then
        verify_apk_cert "${launcher_apk}" "${launcher_apk_cert_sha256}"
      fi
      set +e
      gg_log="$("${ADB}" -s "${serial}" install -r "${launcher_apk}" 2>&1)"
      gg_status=$?
      set -e
      printf '%s\n' "${gg_log}"
      if [[ "${gg_status}" -ne 0 ]] && grep -q INSTALL_FAILED_UPDATE_INCOMPATIBLE <<< "${gg_log}"; then
        die "the installed Ghost Galleon APK was signed with a different key (for example, a debug build). Run 'adb uninstall com.visorcraft.ghostgalleon' first, then retry this installer. The app was not uninstalled automatically."
      elif [[ "${gg_status}" -ne 0 ]]; then
        die "adb install of the Ghost Galleon APK failed"
      fi
      as_root 'cmd role add-role-holder --user 0 android.app.role.HOME com.visorcraft.ghostgalleon' >/dev/null || \
        die "could not set Ghost Galleon as the default Home launcher (android.app.role.HOME)"
      home_holders="$(sh_ cmd role get-role-holders --user 0 android.app.role.HOME || true)"
      if ! grep -qx 'com.visorcraft.ghostgalleon' <<< "${home_holders}"; then
        die "android.app.role.HOME did not settle on com.visorcraft.ghostgalleon (got: ${home_holders:-none})"
      fi
      say "default Home launcher set to com.visorcraft.ghostgalleon"
    fi
  else
    say "skipping Ghost Galleon launcher (--no-launcher)"
  fi

  if [[ "${widevine}" -eq 1 ]]; then
    step "Widevine L3 DRM"
    if [[ -z "${widevine_apex_url:-}" || -z "${widevine_apex_sha256:-}" ]]; then
      say "release.lock pins no Widevine L3 APEX, so Widevine was not installed."
    else
      local -a wv_args=(--lock "${lock}")
      if [[ -n "${widevine_apex}" ]]; then
        wv_args+=(--apex "${widevine_apex}")
      elif [[ -n "${cache_dir}" ]]; then
        wv_args+=(--cache-dir "${cache_dir}")
      fi
      "${here}/install-widevine-l3.sh" "${wv_args[@]}" || \
        die "install-widevine-l3.sh failed. Pass --no-widevine to continue without Widevine L3."
    fi
  else
    say "skipping Widevine L3 DRM (--no-widevine)"
  fi

  step "now"
  guard_report || die "the guard stopped while this ran"
  fan_report
  say ""
  say "Reboot once: the overlays, patched launcher, device identity, GPU, and Widevine L3 modules load on the next boot."
  say "After it comes back, run:  scripts/install-tweaks.sh --check"
  say "That check is what proves both panels still draw. If it fails, hold volume down at power-on"
  say "for Magisk safe mode and remove the last module you added."
}

case "${mode}" in
  check) do_check ;;
  dry)
    say "would: verify the profile and root"
    say "would: install and verify the thermal guard ${guard_version}"
    if [[ "${fixes}" -eq 1 ]]; then
      say "would: include the ONEXSUGAR SUGAR 1 device identity module in the fixes"
      if [[ -n "${display_overlays_zip}" && -n "${display_overlays_sha256}" ]]; then
        say "would: verify ${releasedir}/${display_overlays_zip} and pass it to apply-lineage-fixes.sh with --overlays-zip"
      else
        say "would: run apply-lineage-fixes.sh without a release-pinned overlay zip"
      fi
    fi
    [[ "${gpu}" -eq 1 ]] && say "would: verify and install ${gpu_opengl_zip} and ${gpu_vulkan_zip}"
    if [[ -z "${toolbox_helper_module_zip:-}" || -z "${toolbox_helper_module_sha256:-}" || \
          -z "${toolbox_apk_zip:-}" || -z "${toolbox_apk_sha256:-}" ]]; then
      say "would: skip the Toolbox (nothing pinned in release.lock)"
    else
      say "would: verify and install ${helper_zip} and ${apk}"
      if [[ -n "${toolbox_apk_cert_sha256:-}" ]]; then
        say "would: verify the Toolbox APK signing certificate against release.lock"
      fi
    fi
    if [[ "${launcher}" -eq 1 ]]; then
      if [[ -z "${launcher_apk_zip:-}" || -z "${launcher_apk_sha256:-}" ]]; then
        say "would: skip Ghost Galleon launcher (nothing pinned in release.lock)"
      else
        say "would: verify and install ${launcher_apk}, then set com.visorcraft.ghostgalleon as default Home launcher"
        if [[ -n "${launcher_apk_cert_sha256:-}" ]]; then
          say "would: verify the Ghost Galleon APK signing certificate against release.lock"
        fi
      fi
    else
      say "would: skip Ghost Galleon launcher (--no-launcher)"
    fi
    if [[ "${widevine}" -eq 1 ]]; then
      if [[ -z "${widevine_apex_url:-}" || -z "${widevine_apex_sha256:-}" ]]; then
        say "would: skip Widevine L3 DRM (nothing pinned in release.lock)"
      else
        say "would: verify and install systemless Widevine L3 DRM module (sugar-widevine-l3)"
      fi
    else
      say "would: skip Widevine L3 DRM (--no-widevine)"
    fi
    say "would: ask for one reboot, then verify both panels"
    ;;
  apply) do_apply ;;
esac
