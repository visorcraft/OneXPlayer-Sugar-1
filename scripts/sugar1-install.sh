#!/usr/bin/env bash
# Guided LineageOS 24 installation for the OneXPlayer Sugar 1, slot B only.
# shellcheck disable=SC2154  # measured values are assigned by release/release.lock

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"
workdir="${HOME}/sugar1-lineage"
mode="doctor"
ota=""
gsi=""
magisk_apk=""
no_gpu=0
no_launcher=0
no_widevine=0
widevine_apex=""
next_step=""

usage() {
  cat <<'EOF'
OneXPlayer Sugar 1 — guided LineageOS 24 installer (slot B only)

Usage:
  scripts/sugar1-install.sh [--doctor] [--workdir DIR]
  scripts/sugar1-install.sh --prepare --ota OTA.zip [--gsi GSI.tar.gz] [--workdir DIR]
  scripts/sugar1-install.sh --unlock-check
  scripts/sugar1-install.sh --flash [--workdir DIR]
  scripts/sugar1-install.sh --magisk [--workdir DIR] [--magisk-apk APK]
  scripts/sugar1-install.sh --tweaks [--workdir DIR] [--no-gpu] [--no-launcher] [--no-widevine]

Follow the steps in this order:
  1. --doctor       Read-only host, workdir, and attached-device diagnosis.
  2. --prepare      Verify the pinned OTA and GSI (auto-downloads GSI if omitted)
                    and prepare both the Lineage flash set and stock restore set.
  3. --unlock-check Read-only eligibility check; prints the manual unlock command.
  4. --flash        Preflight, explicit WIPE confirmation, then flash slot B.
  5. --magisk       Auto-download Magisk 31.1 if omitted, open Magisk on the
                    device to patch stock init_boot, and flash init_boot_b only.
  6. --tweaks       Download, verify, and install the guard, fixes, GPU, Toolbox,
                    Ghost Galleon default launcher, and Widevine L3 DRM.

The default workdir is ${HOME}/sugar1-lineage. Unlocking always stays manual:
this program never runs 'fastboot oem unlock', switches slots, or relocks.
EOF
}

die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --doctor|--prepare|--unlock-check|--flash|--magisk|--tweaks)
      mode="${1#--}"
      shift
      ;;
    --workdir) [[ $# -ge 2 ]] || die "--workdir needs a directory"; workdir="$2"; shift 2 ;;
    --ota) [[ $# -ge 2 ]] || die "--ota needs a file"; ota="$2"; shift 2 ;;
    --gsi) [[ $# -ge 2 ]] || die "--gsi needs a file"; gsi="$2"; shift 2 ;;
    --magisk-apk) [[ $# -ge 2 ]] || die "--magisk-apk needs a file"; magisk_apk="$2"; shift 2 ;;
    --no-gpu) no_gpu=1; shift ;;
    --no-launcher) no_launcher=1; shift ;;
    --no-widevine) no_widevine=1; shift ;;
    --widevine-apex) [[ $# -ge 2 ]] || die "--widevine-apex needs a file"; widevine_apex="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

if [[ -f "${lock}" ]]; then
  # shellcheck source=../release/release.lock
  source "${lock}"
fi
stock_display_id="${stock_display_id:-V1.0.10.8.CN.G}"
lineage_display_id="${lineage_display_id:-CP2A.260605.016 release-keys}"
ADB="${ADB:-$(command -v adb || true)}"
FASTBOOT="${FASTBOOT:-$(command -v fastboot || true)}"
WAIT_SLEEP="${WAIT_SLEEP:-2}"
PATCH_WAIT_SECONDS="${PATCH_WAIT_SECONDS:-300}"

download_pinned_upstream() { # url, dest, want_sha, want_bytes, label
  local url="$1" dest="$2" want_sha="$3" want_bytes="$4" label="$5"
  local part got_bytes got_sha
  local -a curl_opts=(-fL --retry 3 --retry-delay 2)
  [[ -n "${url}" ]] || die "no download URL pinned for ${label}"
  [[ -n "${want_sha}" && -n "${want_bytes}" ]] || die "release.lock does not pin ${label} size/SHA-256"
  command -v curl >/dev/null 2>&1 || die "curl is required to download ${label}; install curl or pass the local file"
  command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required to verify ${label}"

  if [[ -f "${dest}" ]]; then
    got_bytes="$(stat -c %s "${dest}")"
    got_sha="$(sha256sum "${dest}" | cut -d' ' -f1)"
    if [[ "${got_bytes}" == "${want_bytes}" && "${got_sha}" == "${want_sha}" ]]; then
      say "cached  ${label} (${dest})"
      return 0
    fi
    say "cached ${label} at ${dest} did not match release.lock; re-downloading"
  fi

  mkdir -p "$(dirname "${dest}")"
  part="${dest}.part.$$"
  rm -f "${part}"
  if [[ -t 1 ]]; then
    curl_opts+=(--progress-bar)
  else
    curl_opts+=(-sS)
  fi
  say "downloading ${label}..."
  if ! curl "${curl_opts[@]}" -o "${part}" "${url}"; then
    rm -f "${part}"
    die "failed to download ${label} from ${url}"
  fi
  got_bytes="$(stat -c %s "${part}")"
  if [[ "${got_bytes}" != "${want_bytes}" ]]; then
    rm -f "${part}"
    die "${label}: downloaded ${got_bytes} bytes, release.lock pins ${want_bytes}"
  fi
  got_sha="$(sha256sum "${part}" | cut -d' ' -f1)"
  if [[ "${got_sha}" != "${want_sha}" ]]; then
    rm -f "${part}"
    die "${label}: downloaded sha256 ${got_sha}, release.lock pins ${want_sha}"
  fi
  mv -f "${part}" "${dest}"
  say "ok  downloaded and verified ${label} (${dest})"
}

require_lock() {
  [[ -f "${lock}" ]] || die "missing ${lock}"
  [[ "${slot:-}" == "b" ]] || die "release.lock must pin slot=b"
}

adb_devices() {
  [[ -n "${ADB}" ]] || return 0
  "${ADB}" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}' || true
}

fastboot_devices() {
  [[ -n "${FASTBOOT}" ]] || return 0
  "${FASTBOOT}" devices 2>/dev/null | awk '$2=="fastboot" {print $1}' || true
}

adb_prop() { # serial, property
  "${ADB}" -s "$1" shell getprop "$2" 2>/dev/null | tr -d '\r' || true
}

fb_serial=""
fb_getvar() {
  local name="$1" output
  output="$("${FASTBOOT}" -s "${fb_serial}" getvar "${name}" 2>&1 || true)"
  printf '%s\n' "${output}" | sed -n -E "s/^(getvar:)?${name}:[[:space:]]*//p" | tail -n 1
}

images_prepared() {
  local name
  [[ -d "${workdir}/images" ]] || return 1
  for name in system.img vendor_boot_gsi.img vbmeta_disabled.img vbmeta_system_disabled.img; do
    [[ -f "${workdir}/images/${name}" ]] || return 1
  done
}

stock_prepared() {
  local name
  [[ -d "${workdir}/stock" ]] || return 1
  for name in system.img vendor_boot.img vbmeta.img vbmeta_system.img init_boot.img; do
    [[ -f "${workdir}/stock/${name}" ]] || return 1
  done
}

print_workdir_status() {
  say ""
  say "Workdir: ${workdir}"
  if stock_prepared; then
    say "  stock/   prepared (all five restore images are present)"
  else
    say "  stock/   not prepared"
  fi
  if images_prepared; then
    say "  images/  prepared (all four Lineage flash images are present)"
  else
    say "  images/  not prepared"
  fi
  if [[ ! -d "${workdir}/release" ]]; then
    say "  release/ not downloaded"
  elif [[ -f "${workdir}/release/SHA256SUMS" && -f "${workdir}/release/SHA256SUMS.minisig" ]] && \
       command -v minisign >/dev/null 2>&1 && \
       "${here}/verify-release.sh" "${workdir}/release" >/dev/null 2>&1; then
    say "  release/ downloaded and verified"
  else
    say "  release/ present but not verified"
  fi
}

print_tool_hints() {
  say ""
  say "Install the missing host tools with one of these commands:"
  say "  Arch/CachyOS:    sudo pacman -S android-tools minisign python lz4 unzip curl coreutils"
  say "  Debian/Ubuntu:   sudo apt install adb fastboot minisign python3 lz4 unzip curl coreutils"
  say "  Fedora:          sudo dnf install android-tools minisign python3 lz4 unzip curl coreutils"
  say "  macOS (brew):    brew install android-platform-tools minisign python lz4 unzip curl coreutils"
}

doctor_tools() {
  local tool missing=0
  say "Host tools:"
  for tool in adb fastboot minisign python3 lz4 unzip curl sha256sum; do
    if command -v "${tool}" >/dev/null 2>&1; then
      printf '  %-10s ok\n' "${tool}"
    else
      printf '  %-10s MISSING\n' "${tool}"
      missing=1
    fi
  done
  [[ "${missing}" -eq 0 ]] || print_tool_hints
}

doctor_fastboot() {
  local unlocked current userspace slot_a ufsno
  userspace="$(fb_getvar is-userspace)"
  if [[ "${userspace}" == "yes" ]]; then
    say "Device is in fastbootd (userspace fastboot)."
    say "For a clean flash or stock restore, run: fastboot reboot bootloader"
    next_step="Run 'fastboot reboot bootloader', then run --doctor again."
    return
  fi

  unlocked="$(fb_getvar unlocked)"
  current="$(fb_getvar current-slot)"
  slot_a="$(fb_getvar slot-unbootable:a)"
  ufsno="$(fb_getvar ufsno)"
  say "Bootloader fastboot: unlocked=${unlocked:-unknown}, current-slot=${current:-unknown}, slot-unbootable:a=${slot_a:-unknown}"
  [[ "${slot_a}" != "yes" ]] || say "WARNING: slot A is unbootable on this unit."
  if [[ "${current}" != "b" ]]; then
    say "WARNING: Sugar 1 only boots slot B. NEVER run 'fastboot set_active a'."
    next_step="Do not flash or change slots; confirm the unit reports current-slot=b."
    return
  fi
  if [[ "${unlocked}" != "yes" ]]; then
    say "Bootloader is locked on slot B."
    say "Run scripts/sugar1-install.sh --unlock-check for the read-only eligibility check."
    if [[ -n "${ufsno}" ]]; then
      say "If eligible, the manual command is: fastboot oem unlock ${ufsno}sxyd"
    fi
    say "Confirm on the device with Volume + Power. Unlocking wipes userdata; this installer never unlocks automatically."
    next_step="Run scripts/sugar1-install.sh --unlock-check, then perform the manual on-device unlock if eligible."
    return
  fi

  say "Bootloader is unlocked on slot B."
  if images_prepared; then
    next_step="Run scripts/sugar1-install.sh --flash --workdir ${workdir}"
  else
    next_step="Run scripts/sugar1-install.sh --prepare --ota /path/to/otapackage.zip --workdir ${workdir} first (downloads GSI automatically)."
  fi
}

doctor_adb() { # serial
  local serial="$1" display suffix oem boot identity apk check_output check_rc=0
  display="$(adb_prop "${serial}" ro.build.display.id)"
  suffix="$(adb_prop "${serial}" ro.boot.slot_suffix)"
  oem="$(adb_prop "${serial}" sys.oem_unlock_allowed)"
  boot="$(adb_prop "${serial}" sys.boot_completed)"
  say "ADB device: build=${display:-unknown}, slot=${suffix:-unknown}, boot_completed=${boot:-unknown}"
  if [[ "${suffix}" != "_b" ]]; then
    say "WARNING: slot ${suffix:-unknown} detected; only slot _b is supported. NEVER switch to slot A."
    next_step="Do not flash this state; restore the measured slot _b configuration first."
    return
  fi
  if [[ "${boot}" != "1" ]]; then
    say "Android has not finished booting; wait for sys.boot_completed=1."
  fi

  if [[ "${display}" == "${stock_display_id}" ]]; then
    say "Stock Android 14 detected on slot _b."
    if [[ "${oem}" != "1" ]]; then
      say "OEM unlocking is off. Enable Developer Options -> OEM unlocking first."
      next_step="Enable Developer Options -> OEM unlocking, then run --doctor again."
    else
      say "OEM unlocking is enabled."
      say "Next: adb reboot bootloader"
      say "Then: scripts/sugar1-install.sh --unlock-check"
      next_step="Run 'adb reboot bootloader', then scripts/sugar1-install.sh --unlock-check."
    fi
  elif [[ "${display}" == "${lineage_display_id}" ]]; then
    say "LineageOS 24 detected on slot _b."
    identity="$("${ADB}" -s "${serial}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
    if [[ "${identity}" != *"uid=0(root)"* ]]; then
      apk="$("${ADB}" -s "${serial}" shell pm path com.topjohnwu.magisk 2>/dev/null | tr -d '\r' || true)"
      if [[ -n "${apk}" ]]; then
        say "Magisk APK is installed, but root is not granted to com.android.shell."
      else
        say "Magisk APK is not installed; root is not available to com.android.shell."
      fi
      next_step="Run scripts/sugar1-install.sh --magisk --workdir ${workdir}"
      return
    fi

    say "Shell root is available; running the read-only tweaks check."
    check_output="$("${here}/install-tweaks.sh" --check 2>&1)" || check_rc=$?
    printf '%s\n' "${check_output}"
    if [[ "${check_rc}" -eq 0 ]] && ! grep -Eq 'NOT running|NOT both on|NOT registered|absent|not installed' <<< "${check_output}"; then
      say "All modules, thermal guard, panels, Toolbox, Ghost Galleon launcher, and Widevine L3 are healthy."
      next_step="No installation step is needed; keep this verified workdir for recovery."
    else
      say "The post-install state is incomplete or unhealthy."
      next_step="Run scripts/sugar1-install.sh --tweaks --workdir ${workdir}, reboot once, then run scripts/install-tweaks.sh --check."
    fi
  else
    say "WARNING: unmeasured build '${display:-unknown}'. The guarded scripts refuse this build."
    next_step="Use the pinned stock or Lineage build; do not flash this unmeasured state."
  fi
}

doctor_device() {
  local -a adb_list=() fb_list=()
  local adb_count fb_count
  mapfile -t adb_list < <(adb_devices)
  mapfile -t fb_list < <(fastboot_devices)
  adb_count="${#adb_list[@]}"
  fb_count="${#fb_list[@]}"
  say ""
  say "USB device:"
  if [[ -z "${ADB}" && -z "${FASTBOOT}" ]]; then
    say "  adb and fastboot are unavailable, so no device can be probed."
    next_step="Install the host tools, enable USB debugging or enter the bootloader, then run --doctor again."
    return
  fi
  if [[ "${adb_count}" -gt 1 || "${fb_count}" -gt 1 || ( "${adb_count}" -gt 0 && "${fb_count}" -gt 0 ) ]]; then
    say "WARNING: multiple ADB/fastboot device states detected. Unplug other Android devices."
    next_step="Leave only the Sugar 1 attached, then run --doctor again."
    return
  fi
  if [[ "${adb_count}" -eq 0 && "${fb_count}" -eq 0 ]]; then
    say "  No device detected."
    say "  In Android, enable Developer Options -> USB debugging and authorize this computer."
    say "  Or enter the bootloader with: adb reboot bootloader"
    next_step="Attach one authorized ADB device or one bootloader-fastboot device, then run --doctor again."
    return
  fi
  if [[ "${fb_count}" -eq 1 ]]; then
    if [[ -z "${FASTBOOT}" ]]; then
      say "fastboot is unavailable; install platform-tools."
      next_step="Install fastboot, then run --doctor again."
      return
    fi
    fb_serial="${fb_list[0]}"
    doctor_fastboot
    return
  fi
  if [[ -z "${ADB}" ]]; then
    say "adb is unavailable; install platform-tools."
    next_step="Install adb, then run --doctor again."
    return
  fi
  doctor_adb "${adb_list[0]}"
}

do_doctor() {
  say "Sugar 1 doctor — read-only host and device checks"
  doctor_tools
  print_workdir_status
  doctor_device
  say ""
  say "Next step: ${next_step:-run --doctor again after correcting the reported state.}"
}

require_one_bootloader() {
  local -a adb_list=() fb_list=()
  local serial display suffix oem
  [[ -n "${FASTBOOT}" ]] || die "fastboot not found; install platform-tools or set FASTBOOT="
  mapfile -t fb_list < <(fastboot_devices)
  mapfile -t adb_list < <(adb_devices)
  if [[ "${#fb_list[@]}" -eq 0 && "${#adb_list[@]}" -eq 1 ]]; then
    serial="${adb_list[0]}"
    display="$(adb_prop "${serial}" ro.build.display.id)"
    suffix="$(adb_prop "${serial}" ro.boot.slot_suffix)"
    oem="$(adb_prop "${serial}" sys.oem_unlock_allowed)"
    say "Device is currently booted in Android (build=${display:-unknown}, slot=${suffix:-unknown}, oem_unlock_allowed=${oem:-unknown}), not bootloader fastboot."
    if [[ "${suffix}" != "_b" ]]; then
      die "only slot _b is supported (found '${suffix:-unknown}'); NEVER run set_active a"
    fi
    if [[ "${oem}" != "1" ]]; then
      die "OEM unlocking is OFF. Enable Settings -> System -> Developer options -> OEM unlocking first, then run 'adb reboot bootloader' and re-run --unlock-check."
    fi
    die "OEM unlocking is ON. Run 'adb reboot bootloader', wait for the bootloader screen, then run 'scripts/sugar1-install.sh --unlock-check' again."
  fi
  [[ "${#fb_list[@]}" -eq 1 ]] || die "expected exactly one fastboot device, found ${#fb_list[@]}; unplug other Android devices"
  [[ "${#adb_list[@]}" -eq 0 ]] || die "simultaneous ADB and fastboot devices are attached; unplug other Android devices"
  fb_serial="${fb_list[0]}"
  [[ "$(fb_getvar is-userspace)" != "yes" ]] || die "device is in fastbootd; run 'fastboot reboot bootloader' first"
}

do_unlock_check() {
  require_lock
  require_one_bootloader
  local unlocked current slot_a ufsno ability_output ability
  unlocked="$(fb_getvar unlocked)"
  current="$(fb_getvar current-slot)"
  slot_a="$(fb_getvar slot-unbootable:a)"
  ufsno="$(fb_getvar ufsno)"
  ability_output="$("${FASTBOOT}" -s "${fb_serial}" flashing get_unlock_ability 2>&1 || true)"
  ability="$(sed -n -E 's/.*get_unlock_ability:[[:space:]]*([01]).*/\1/p' <<< "${ability_output}" | tail -n 1)"
  say "Bootloader: unlocked=${unlocked:-unknown}, current-slot=${current:-unknown}, slot-unbootable:a=${slot_a:-unknown}, get_unlock_ability=${ability:-unknown}"
  [[ "${current}" == "b" ]] || die "current-slot is '${current:-unknown}'; only slot b is supported. NEVER run set_active a."
  if [[ "${unlocked}" == "yes" ]]; then
    say "Bootloader is already unlocked on slot B — do NOT unlock again."
    say "Confirming an unlock wipes userdata. No unlock command was sent."
    return 0
  fi
  [[ "${ability}" == "1" ]] || die "get_unlock_ability is '${ability:-unknown}', expected 1. Enable Developer Options -> OEM unlocking in Android first."
  [[ -n "${ufsno}" ]] || die "fastboot returned an empty ufsno; the unit-specific unlock token is unavailable"
  say ""
  say "Eligibility check passed. Unlocking stays manual and wipes userdata."
  say "Follow these 3 steps:"
  say "  1. Run this exact command yourself:"
  say "       fastboot oem unlock ${ufsno}sxyd"
  say "  2. On the Sugar 1: press Volume to highlight UNLOCK THE BOOTLOADER, then press Power to confirm."
  say "  3. After the wipe and reboot, finish setup, re-enable USB debugging, and run:"
  say "       scripts/sugar1-install.sh --flash --workdir ${workdir}"
  say ""
  say "No unlock command was sent by this script."
}

do_prepare() {
  require_lock
  [[ -n "${ota}" ]] || die "--prepare requires --ota OTA.zip (the pinned GSI downloads automatically if --gsi is omitted)"
  if [[ -z "${gsi}" ]]; then
    local gsi_url="${GSI_URL:-${gsi_archive_url:-}}"
    local gsi_name="${gsi_archive_name:-lineage-24.0-20261205-UNOFFICIAL-arm64-gsi.img.tar.gz}"
    gsi="${workdir}/downloads/${gsi_name}"
    download_pinned_upstream "${gsi_url}" "${gsi}" "${gsi_archive_sha256:-}" "${gsi_archive_bytes:-}" "LineageOS 24 GSI"
  fi
  "${here}/prepare-images.sh" --ota "${ota}" --gsi "${gsi}" --out "${workdir}"
  "${here}/flash-lineage.sh" --verify-images --images "${workdir}/images" --stock "${workdir}/stock"
}

do_flash() {
  require_lock
  [[ -d "${workdir}/images" ]] || die "missing ${workdir}/images; run --prepare first"
  [[ -d "${workdir}/stock" ]] || die "missing ${workdir}/stock; run --prepare first"
  "${here}/flash-lineage.sh" --preflight --images "${workdir}/images" --stock "${workdir}/stock"
  [[ -t 0 ]] || die "--flash is interactive; run it from a terminal and type WIPE to confirm userdata erasure"
  local confirmation
  say ""
  say "WARNING: flashing erases userdata and metadata. Slot A is not a fallback."
  read -r -p "Type WIPE to confirm userdata erasure: " confirmation
  [[ "${confirmation}" == "WIPE" ]] || die "confirmation did not match WIPE; nothing was flashed"
  "${here}/flash-lineage.sh" --apply --images "${workdir}/images" --stock "${workdir}/stock" --wipe-userdata
}

list_device_patched() { # serial
  "${ADB}" -s "$1" shell ls -1t '/sdcard/Download/magisk_patched-*.img' 2>/dev/null | tr -d '\r' || true
}

device_file_bytes() { # serial, remote path
  "${ADB}" -s "$1" shell stat -c %s "$2" 2>/dev/null | tr -d '\r' || true
}

do_magisk() {
  require_lock
  [[ -d "${workdir}/stock" ]] || die "missing ${workdir}/stock; run --prepare first"
  if "${here}/install-magisk.sh" --check >/dev/null 2>&1; then
    say "Magisk and com.android.shell root are already active; skipping Magisk install."
    say "Next step: scripts/sugar1-install.sh --tweaks --workdir ${workdir}"
    return 0
  fi
  if [[ -z "${magisk_apk}" ]]; then
    local apk_url="${MAGISK_APK_URL:-${magisk_apk_url:-}}"
    local apk_name="${magisk_apk_name:-Magisk-v31.1.apk}"
    magisk_apk="${workdir}/downloads/${apk_name}"
    download_pinned_upstream "${apk_url}" "${magisk_apk}" "${magisk_apk_sha256:-}" "${magisk_apk_bytes:-}" "Magisk APK"
  fi

  local -a adb_list=()
  local serial="" entry size want_bytes deadline last_hint found="" prev_found="" stable=0
  want_bytes="${stock_init_boot_bytes:-8388608}"
  declare -A before_patched=()
  mapfile -t adb_list < <(adb_devices)
  if [[ "${#adb_list[@]}" -eq 1 ]]; then
    serial="${adb_list[0]}"
    while IFS= read -r entry; do
      [[ -z "${entry}" ]] || before_patched["${entry}"]=1
    done < <(list_device_patched "${serial}")
  fi

  "${here}/install-magisk.sh" --prepare --stock "${workdir}/stock" --magisk-apk "${magisk_apk}"

  if [[ -z "${serial}" ]]; then
    mapfile -t adb_list < <(adb_devices)
    [[ "${#adb_list[@]}" -eq 1 ]] || die "expected one ADB device after --prepare"
    serial="${adb_list[0]}"
  fi

  say ""
  say "Watching /sdcard/Download automatically for the new ${want_bytes}-byte magisk_patched-*.img..."
  deadline=$(( SECONDS + PATCH_WAIT_SECONDS ))
  last_hint="${SECONDS}"
  while (( SECONDS <= deadline )); do
    found=""
    while IFS= read -r entry; do
      [[ -n "${entry}" ]] || continue
      if [[ -z "${before_patched[${entry}]+x}" ]]; then
        size="$(device_file_bytes "${serial}" "${entry}")"
        if [[ "${size}" == "${want_bytes}" ]]; then
          found="${entry}"
          break
        fi
      fi
    done < <(list_device_patched "${serial}")

    if [[ -n "${found}" ]]; then
      if [[ "${found}" == "${prev_found}" ]]; then
        stable=$(( stable + 1 ))
      else
        prev_found="${found}"
        stable=1
      fi
      if [[ "${stable}" -ge 2 ]]; then
        say "detected new patched image: ${found}"
        "${here}/install-magisk.sh" --flash-patched --stock "${workdir}/stock" --wait-root
        return 0
      fi
    else
      prev_found=""
      stable=0
    fi

    if (( SECONDS - last_hint >= 15 )); then
      say "still waiting for magisk_patched-*.img in /sdcard/Download ($(( deadline - SECONDS ))s left)..."
      last_hint="${SECONDS}"
    fi
    sleep "${WAIT_SLEEP}"
  done

  die "no new ${want_bytes}-byte magisk_patched-*.img appeared within ${PATCH_WAIT_SECONDS} seconds. Once saved, finish with: scripts/install-magisk.sh --flash-patched --stock ${workdir}/stock --wait-root"
}

do_tweaks() {
  require_lock
  "${here}/fetch-release.sh" "${workdir}/release"
  local -a tweak_args=(--release-dir "${workdir}/release" --cache-dir "${workdir}/downloads")
  [[ "${no_gpu}" -eq 0 ]] || tweak_args+=(--no-gpu)
  [[ "${no_launcher}" -eq 0 ]] || tweak_args+=(--no-launcher)
  [[ "${no_widevine}" -eq 0 ]] || tweak_args+=(--no-widevine)
  [[ -z "${widevine_apex}" ]] || tweak_args+=(--widevine-apex "${widevine_apex}")
  "${here}/install-tweaks.sh" "${tweak_args[@]}"
  say ""
  say "Reboot once, then run: scripts/install-tweaks.sh --check"
}

case "${mode}" in
  doctor)
    set +e
    do_doctor
    exit 0
    ;;
  prepare) do_prepare ;;
  unlock-check) do_unlock_check ;;
  flash) do_flash ;;
  magisk) do_magisk ;;
  tweaks) do_tweaks ;;
esac
