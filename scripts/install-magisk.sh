#!/usr/bin/env bash
# Install or remove Magisk 31.1 on the OneXPlayer Sugar 1, and nothing else.
#
# The only writable partition is init_boot_b. This script never flashes boot,
# never writes slot A, never unlocks or relocks, and never switches slots. A
# patched image must match the stock image's exact size, carry ANDROID! magic,
# and differ from the pinned stock SHA-256 before fastboot is entered.
#
# Usage:
#   scripts/install-magisk.sh --check
#   scripts/install-magisk.sh --prepare --stock DIR [--magisk-apk APK]
#   scripts/install-magisk.sh --flash-patched --stock DIR [--patched FILE] [--wait-root]
#   scripts/install-magisk.sh --restore-stock --stock DIR
#
# Optional: --lock FILE --log FILE. ADB= and FASTBOOT= select host binaries;
# WAIT_SLEEP=2 and ROOT_WAIT_SECONDS=300 control polling.

# shellcheck disable=SC2154  # pinned values are assigned by release/release.lock
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"

mode=""
stock=""
magisk_apk=""
patched=""
wait_root=0
log=""
fb=""
staged=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check|--prepare|--flash-patched|--restore-stock) mode="${1#--}"; shift ;;
    --stock) stock="${2:-}"; shift 2 ;;
    --magisk-apk) magisk_apk="${2:-}"; shift 2 ;;
    --patched) patched="${2:-}"; shift 2 ;;
    --wait-root) wait_root=1; shift ;;
    --lock) lock="${2:-}"; shift 2 ;;
    --log) log="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

usage() { sed -n '2,17p' "$0"; }
die() { printf 'REFUSED: %s\n' "$*" >&2; exit 1; }

[[ -n "${mode}" ]] || { usage; exit 2; }
if [[ "${mode}" != "check" ]]; then
  [[ -n "${stock}" ]] || die "--stock DIR is required: verified stock init_boot.img is the way back"
  [[ -d "${stock}" ]] || die "${stock} is not a directory"
fi

[[ -n "${log}" ]] || log="${PWD}/install-magisk-$(date +%Y%m%d-%H%M%S).log"
: >"${log}"
say() { printf '%s\n' "$*" | tee -a "${log}"; }
trap '[[ -z "${staged}" ]] || rm -f "${staged}"' EXIT

[[ -f "${lock}" ]] || die "missing ${lock}: nothing is pinned, so nothing is flashed"
# shellcheck source=../release/release.lock
source "${lock}"
for key in lineage_display_id slot stock_init_boot_sha256 stock_init_boot_bytes magisk_version_code; do
  [[ -n "${!key:-}" ]] || die "${lock} does not pin ${key}"
done
[[ "${slot}" == "b" ]] || die "release.lock pins slot '${slot}'; this helper only writes slot b"
[[ "${stock_init_boot_bytes}" == "8388608" ]] || \
  die "release.lock pins stock_init_boot_bytes=${stock_init_boot_bytes}; exactly 8388608 is required"
[[ "${magisk_version_code}" =~ ^[0-9]+$ ]] || die "release.lock has a non-numeric magisk_version_code"

ADB="${ADB:-$(command -v adb || true)}"
FASTBOOT="${FASTBOOT:-$(command -v fastboot || true)}"
WAIT_SLEEP="${WAIT_SLEEP:-2}"
ROOT_WAIT_SECONDS="${ROOT_WAIT_SECONDS:-300}"
[[ "${WAIT_SLEEP}" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "WAIT_SLEEP must be a non-negative number"
[[ "${ROOT_WAIT_SECONDS}" =~ ^[0-9]+$ ]] || die "ROOT_WAIT_SECONDS must be a non-negative integer"
if [[ "${mode}" == "flash-patched" || "${mode}" == "restore-stock" ]]; then
  [[ -n "${FASTBOOT}" ]] || die "fastboot not found. Install platform-tools or set FASTBOOT=."
fi
[[ -n "${ADB}" ]] || die "adb not found. Install platform-tools or set ADB=."

verify_file() {
  local file="$1" want_sha="$2" want_bytes="$3" label="$4" got_sha got_bytes
  [[ -f "${file}" ]] || die "${label}: ${file} is missing"
  got_bytes="$(stat -c %s "${file}")"
  [[ "${got_bytes}" == "${want_bytes}" ]] || \
    die "${label}: ${file} is ${got_bytes} bytes, release.lock pins ${want_bytes}"
  got_sha="$(sha256sum "${file}" | cut -d' ' -f1)"
  [[ "${got_sha}" == "${want_sha}" ]] || \
    die "${label}: sha256 ${got_sha}, release.lock pins ${want_sha}"
  say "ok  ${label} ($(basename "${file}"))"
}

verify_stock() {
  verify_file "${stock}/init_boot.img" "${stock_init_boot_sha256}" "${stock_init_boot_bytes}" "stock init_boot.img"
}

verify_patched() {
  local file="$1" got_bytes got_magic got_sha
  [[ -f "${file}" ]] || die "patched image: ${file} is missing"
  got_bytes="$(stat -c %s "${file}")"
  [[ "${got_bytes}" == "${stock_init_boot_bytes}" ]] || \
    die "patched image: ${file} is ${got_bytes} bytes, expected exactly ${stock_init_boot_bytes}"
  got_magic="$(LC_ALL=C head -c 8 "${file}")"
  [[ "${got_magic}" == "ANDROID!" ]] || \
    die "patched image: missing ANDROID! header magic"
  got_sha="$(sha256sum "${file}" | cut -d' ' -f1)"
  [[ "${got_sha}" != "${stock_init_boot_sha256}" ]] || \
    die "patched image is the unpatched stock image; refusing to flash it via --flash-patched"
  say "ok  patched image ${file} (${got_bytes} bytes, ANDROID!, differs from stock)"
}

adb_one() { "${ADB}" devices | awk 'NR>1 && $2=="device" {print $1}'; }
fb_one() { "${FASTBOOT}" devices | awk '$2=="fastboot" {print $1}'; }

require_one_adb() {
  local -a list
  mapfile -t list < <(adb_one)
  [[ "${#list[@]}" -eq 1 ]] || die "expected exactly one adb device, found ${#list[@]}. Unplug every other Android device."
  printf '%s' "${list[0]}"
}

require_one_fb() {
  local -a list
  mapfile -t list < <(fb_one)
  [[ "${#list[@]}" -eq 1 ]] || die "expected exactly one fastboot device, found ${#list[@]}. Unplug every other fastboot device."
  printf '%s' "${list[0]}"
}

check_android() {
  local serial="$1" suffix display boot
  suffix="$("${ADB}" -s "${serial}" shell getprop ro.boot.slot_suffix | tr -d '\r')"
  display="$("${ADB}" -s "${serial}" shell getprop ro.build.display.id | tr -d '\r')"
  boot="$("${ADB}" -s "${serial}" shell getprop sys.boot_completed | tr -d '\r')"
  [[ "${suffix}" == "_b" ]] || die "the running slot is '${suffix:-unknown}'; this helper only writes slot b"
  [[ "${display}" == "${lineage_display_id}" ]] || \
    die "the running build is '${display}'; expected '${lineage_display_id}'"
  [[ "${boot}" == "1" ]] || die "Android has not finished booting (sys.boot_completed=${boot:-unset})"
  say "android: slot ${suffix}, build ${display}, boot completed"
}

fb_getvar() {
  local name="$1" out
  out="$("${FASTBOOT}" -s "${fb}" getvar "${name}" 2>&1 || true)"
  printf '%s\n' "${out}" | sed -n -E "s/^(getvar:)?${name}:[[:space:]]*//p" | tail -n 1
}

wait_for_fb() {
  local tries=0
  while [[ "${tries}" -lt 60 ]]; do
    if [[ -n "$(fb_one)" ]]; then return 0; fi
    tries=$(( tries + 1 ))
    sleep "${WAIT_SLEEP}"
  done
  die "no fastboot device after 60 polling intervals"
}

wait_for_android() {
  local tries=0 serial
  while [[ "${tries}" -lt 150 ]]; do
    serial="$(adb_one | head -n 1 || true)"
    if [[ -n "${serial}" ]]; then
      if [[ "$("${ADB}" -s "${serial}" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; then
        return 0
      fi
    fi
    tries=$(( tries + 1 ))
    sleep "${WAIT_SLEEP}"
  done
  die "Android did not report sys.boot_completed=1 after the reboot"
}

check_bootloader() {
  local unlocked current userspace
  unlocked="$(fb_getvar unlocked)"
  current="$(fb_getvar current-slot)"
  userspace="$(fb_getvar is-userspace)"
  [[ "${unlocked}" == "yes" ]] || \
    die "fastboot getvar unlocked is '${unlocked:-unknown}'. This script never unlocks; unlock manually first."
  [[ "${current}" == "b" ]] || die "current-slot is '${current:-unknown}'; this helper only writes slot b"
  [[ "${userspace}" != "yes" ]] || die "is-userspace=yes is fastbootd; bootloader fastboot is required for init_boot_b"
  say "bootloader: unlocked, current-slot b, not fastbootd"
}

enter_bootloader() {
  local serial
  local -a list
  mapfile -t list < <(adb_one)
  [[ "${#list[@]}" -le 1 ]] || die "expected exactly one adb device, found ${#list[@]}. Unplug every other Android device."
  if [[ "${#list[@]}" -eq 1 ]]; then
    [[ -z "$(fb_one)" ]] || die "simultaneous ADB and fastboot devices are attached; unplug every other device so the target is unambiguous"
    serial="${list[0]}"
    check_android "${serial}"
    say "rebooting to the bootloader"
    "${ADB}" -s "${serial}" reboot bootloader >>"${log}" 2>&1 || die "adb reboot bootloader failed"
  fi
  wait_for_fb
  fb="$(require_one_fb)"
  check_bootloader
}

fail_write() {
  say "STOP. fastboot flash init_boot_b failed. Nothing was retried."
  exit 1
}

fb_flash() {
  [[ "$1" == "init_boot_b" ]] || die "refusing to flash '$1': only init_boot_b is allowed"
  local part="$1" file="$2"
  [[ -f "${file}" ]] || die "flash input ${file} is missing"
  say "flash ${part} <- ${file}"
  "${FASTBOOT}" -s "${fb}" flash "${part}" "${file}" >>"${log}" 2>&1 || fail_write
}

reboot_android() {
  say "fastboot reboot"
  "${FASTBOOT}" -s "${fb}" reboot >>"${log}" 2>&1 || die "fastboot reboot failed"
  wait_for_android
  say "android: boot completed"
}

root_and_magisk_ok() {
  local serial="$1" identity version
  identity="$("${ADB}" -s "${serial}" shell su -c id 2>/dev/null || true)"
  [[ "${identity}" == *"uid=0(root)"* ]] || return 1
  version="$("${ADB}" -s "${serial}" shell su -c 'magisk -V' 2>/dev/null | tr -d '\r' || true)"
  [[ "${version}" =~ ^[0-9]+$ ]] || return 1
  [[ "${version}" -ge "${magisk_version_code}" ]]
}

open_magisk_app() {
  local serial="$1"
  "${ADB}" -s "${serial}" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  "${ADB}" -s "${serial}" shell wm dismiss-keyguard >/dev/null 2>&1 || true
  if "${ADB}" -s "${serial}" shell am start -n com.topjohnwu.magisk/.ui.MainActivity >>"${log}" 2>&1; then
    say "opened Magisk on the device"
  fi
}

wait_for_root() {
  local deadline serial last_hint
  deadline=$(( SECONDS + ROOT_WAIT_SECONDS ))
  last_hint="${SECONDS}"
  while (( SECONDS <= deadline )); do
    serial="$(adb_one | head -n 1 || true)"
    if [[ -n "${serial}" ]] && root_and_magisk_ok "${serial}"; then
      say "root: uid=0(root), Magisk $("${ADB}" -s "${serial}" shell su -c 'magisk -V' | tr -d '\r')"
      return 0
    fi
    if (( SECONDS - last_hint >= 15 )); then
      say "waiting for com.android.shell root grant in Magisk ($(( deadline - SECONDS ))s left)..."
      last_hint="${SECONDS}"
    fi
    sleep "${WAIT_SLEEP}"
  done
  die "shell root with Magisk at least ${magisk_version_code} was not available within ${ROOT_WAIT_SECONDS} seconds"
}

print_patch_instructions() {
  say ""
  say "On the Sugar 1 (Magisk is open):"
  say "  1. Tap Install"
  say "  2. Tap Select and Patch a File"
  say "  3. Pick Download/sugar1-stock-init_boot.img -> Let's Go"
  say "Then run: scripts/install-magisk.sh --flash-patched --stock ${stock} --wait-root"
}

print_root_instructions() {
  say ""
  say "On the Sugar 1 (Magisk is open; Magisk 31.1 does not show a root popup):"
  say "  1. Open the Superuser tab (shield icon)"
  say "  2. Tap + -> filter 'shell' -> grant com.android.shell"
  say "  3. Leave Zygisk off"
}

do_check() {
  local serial identity version apk
  say "-- check (read-only)"
  serial="$(require_one_adb)"
  check_android "${serial}"
  identity="$("${ADB}" -s "${serial}" shell su -c id 2>/dev/null || true)"
  if [[ "${identity}" != *"uid=0(root)"* ]]; then
    apk="$("${ADB}" -s "${serial}" shell pm path com.topjohnwu.magisk 2>/dev/null || true)"
    if [[ -n "${apk}" ]]; then
      say "Magisk APK is installed; root is not granted to com.android.shell."
    else
      say "Magisk APK is not installed; root is not granted to com.android.shell."
    fi
    die "root is not granted to com.android.shell (su output: '${identity:-none}')"
  fi
  [[ "${identity}" == *"uid=0(root)"* ]] || die "su did not return uid=0(root)"
  version="$("${ADB}" -s "${serial}" shell su -c 'magisk -V' 2>/dev/null | tr -d '\r' || true)"
  [[ "${version}" =~ ^[0-9]+$ ]] || die "Magisk is not available through su (magisk -V returned '${version:-nothing}')"
  [[ "${version}" -ge "${magisk_version_code}" ]] || \
    die "Magisk ${version} is installed; need at least ${magisk_version_code}"
  say "root: uid=0(root), Magisk ${version}"
  say "check passed"
}

do_prepare() {
  local serial remote pushed_sha
  say "-- prepare Magisk patching input"
  verify_stock
  if [[ -n "${magisk_apk}" ]]; then
    for key in magisk_apk_sha256 magisk_apk_bytes; do
      [[ -n "${!key:-}" ]] || die "${lock} does not pin ${key}"
    done
    verify_file "${magisk_apk}" "${magisk_apk_sha256}" "${magisk_apk_bytes}" "Magisk APK"
  fi
  serial="$(require_one_adb)"
  check_android "${serial}"
  if [[ -n "${magisk_apk}" ]]; then
    "${ADB}" -s "${serial}" install -r "${magisk_apk}" >>"${log}" 2>&1 || die "adb install -r failed for ${magisk_apk}"
    say "installed verified Magisk APK"
  fi
  remote=/sdcard/Download/sugar1-stock-init_boot.img
  "${ADB}" -s "${serial}" push "${stock}/init_boot.img" "${remote}" >>"${log}" 2>&1 || die "adb push to ${remote} failed"
  pushed_sha="$("${ADB}" -s "${serial}" shell sha256sum "${remote}" 2>/dev/null | awk 'NR==1 {print $1}' | tr -d '\r')" || \
    die "could not hash ${remote} on the device"
  [[ "${pushed_sha}" == "${stock_init_boot_sha256}" ]] || \
    die "device copy sha256 ${pushed_sha:-unknown}, expected ${stock_init_boot_sha256}"
  say "ok  device ${remote} matches stock SHA-256"
  open_magisk_app "${serial}"
  print_patch_instructions
}

obtain_patched() {
  local serial newest
  local -a candidates
  if [[ -n "${patched}" ]]; then
    verify_patched "${patched}"
    return 0
  fi
  serial="$(require_one_adb)"
  check_android "${serial}"
  mapfile -t candidates < <("${ADB}" -s "${serial}" shell ls -1t '/sdcard/Download/magisk_patched-*.img' 2>/dev/null | tr -d '\r')
  [[ "${#candidates[@]}" -gt 0 && -n "${candidates[0]:-}" ]] || \
    die "no /sdcard/Download/magisk_patched-*.img found; patch the stock image in Magisk first"
  newest="${candidates[0]}"
  staged="$(mktemp "${stock}/.init_boot_b-magisk-patched.img.XXXXXX")"
  "${ADB}" -s "${serial}" pull "${newest}" "${staged}" >>"${log}" 2>&1 || die "adb pull ${newest} failed"
  verify_patched "${staged}"
  patched="${stock}/init_boot_b-magisk-patched.img"
  mv "${staged}" "${patched}"
  staged=""
  say "saved newest patched image ${newest} to ${patched}"
}

do_flash_patched() {
  local serial=""
  say "-- flash Magisk-patched init_boot_b"
  verify_stock
  obtain_patched
  enter_bootloader
  fb_flash init_boot_b "${patched}"
  reboot_android
  serial="$(adb_one | head -n 1 || true)"
  [[ -z "${serial}" ]] || open_magisk_app "${serial}"
  print_root_instructions
  if [[ "${wait_root}" -eq 1 ]]; then
    wait_for_root
  fi
}

do_restore_stock() {
  say "-- restore stock init_boot_b"
  verify_stock
  enter_bootloader
  fb_flash init_boot_b "${stock}/init_boot.img"
  reboot_android
  say "Stock init_boot_b is restored; Magisk is removed from slot b."
}

case "${mode}" in
  check) do_check ;;
  prepare) do_prepare ;;
  flash-patched) do_flash_patched ;;
  restore-stock) do_restore_stock ;;
esac
