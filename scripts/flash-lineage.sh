#!/usr/bin/env bash
# Flash LineageOS 24 onto a OneXPlayer Sugar 1, and nothing else.
#
# This is the guarded form of the flash recorded in SETUP.md. It writes only
# the names on the allowlist in LINEAGE.md, always with the explicit _b
# suffix, and only from files whose SHA-256 matches release/release.lock. It
# never unlocks, never relocks, never switches the active slot, never cancels
# a snapshot, never retries a write that failed, and never writes a name on
# the denylist even if one is handed to it.
#
# Unlocking stays manual: it needs this unit's own token and a key press on
# the device, and confirming it wipes userdata. UNLOCK.md has that procedure.
#
# Usage:
#   scripts/flash-lineage.sh --verify-images --images DIR --stock DIR
#   scripts/flash-lineage.sh --preflight     --images DIR --stock DIR
#   scripts/flash-lineage.sh --apply         --images DIR --stock DIR --wipe-userdata
#   scripts/flash-lineage.sh --restore-stock --images DIR --stock DIR --keep-userdata
#
# --preflight writes nothing. --apply runs the same checks again immediately
# before its first write. Every refusal says what it refused, and stops.

# shellcheck disable=SC2154  # every pinned value below is assigned by release/release.lock
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"

mode=""
images=""
stock=""
wipe=0
keep=0
battery_confirmed=0
log=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --verify-images|--preflight|--apply|--restore-stock) mode="${1#--}"; shift ;;
    --images) images="${2:-}"; shift 2 ;;
    --stock) stock="${2:-}"; shift 2 ;;
    --wipe-userdata) wipe=1; shift ;;
    --keep-userdata) keep=1; shift ;;
    --battery-confirmed) battery_confirmed=1; shift ;;
    --log) log="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

usage() { sed -n '2,24p' "$0"; }

die() { printf 'REFUSED: %s\n' "$*" >&2; exit 1; }

[[ -n "${mode}" ]] || { usage; exit 2; }
[[ -n "${images}" ]] || die "--images DIR is required (the four prepared files)"
[[ -d "${images}" ]] || die "${images} is not a directory"
if [[ "${mode}" != "verify-images" ]]; then
  # No verified way back is the one condition this script will not flash under.
  [[ -n "${stock}" ]] || die "--stock DIR is required: the stock restore images are the only way back"
  [[ -d "${stock}" ]] || die "${stock} is not a directory"
fi

[[ -n "${log}" ]] || log="${PWD}/flash-lineage-$(date +%Y%m%d-%H%M%S).log"
: >"${log}"
say() { printf '%s\n' "$*" | tee -a "${log}"; }

[[ -f "${lock}" ]] || die "missing ${lock}: nothing is pinned, so nothing is flashed"
# shellcheck source=../release/release.lock
source "${lock}"
for key in stock_display_id lineage_display_id slot \
           system_img_sha256 system_img_bytes \
           vendor_boot_gsi_sha256 vendor_boot_gsi_bytes \
           vbmeta_disabled_sha256 vbmeta_system_disabled_sha256 \
           stock_system_img_sha256 stock_system_img_bytes \
           stock_vendor_boot_sha256 stock_vbmeta_sha256 stock_vbmeta_system_sha256 \
           logical_partitions cows snapshot_update_status; do
  [[ -n "${!key:-}" ]] || die "${lock} does not pin ${key}"
done

FASTBOOT="${FASTBOOT:-$(command -v fastboot || true)}"
ADB="${ADB:-$(command -v adb || true)}"
[[ -n "${FASTBOOT}" ]] || die "fastboot not found. Install platform-tools or set FASTBOOT=."

# The allowlist from LINEAGE.md, split by phase. A bootloader fastboot cannot
# see logical partitions, and fastbootd is where super metadata is rewritten.
bootloader_allow="vendor_boot_b vbmeta_b vbmeta_system_b"
fastbootd_allow="system_b"

verify_file() {
  local file="$1" want_sha="$2" want_bytes="$3" label="$4" got_sha got_bytes
  [[ -f "${file}" ]] || die "${label}: ${file} is missing"
  if [[ -n "${want_bytes}" ]]; then
    got_bytes="$(stat -c %s "${file}")"
    [[ "${got_bytes}" == "${want_bytes}" ]] || \
      die "${label}: ${file} is ${got_bytes} bytes, release.lock pins ${want_bytes}"
  fi
  got_sha="$(sha256sum "${file}" | cut -d' ' -f1)"
  [[ "${got_sha}" == "${want_sha}" ]] || \
    die "${label}: sha256 ${got_sha}, release.lock pins ${want_sha}"
  say "ok  ${label} ($(basename "${file}"))"
}

verify_images() {
  say "-- verifying the prepared flash set in ${images}"
  verify_file "${images}/system.img" "${system_img_sha256}" "${system_img_bytes}" "Lineage system.img"
  verify_file "${images}/vendor_boot_gsi.img" "${vendor_boot_gsi_sha256}" "${vendor_boot_gsi_bytes}" "vendor_boot_gsi.img"
  verify_file "${images}/vbmeta_disabled.img" "${vbmeta_disabled_sha256}" "" "vbmeta_disabled.img"
  verify_file "${images}/vbmeta_system_disabled.img" "${vbmeta_system_disabled_sha256}" "" "vbmeta_system_disabled.img"
  if [[ -n "${stock}" ]]; then
    say "-- verifying the stock restore set in ${stock}"
    verify_file "${stock}/system.img" "${stock_system_img_sha256}" "${stock_system_img_bytes}" "stock system.img"
    verify_file "${stock}/vendor_boot.img" "${stock_vendor_boot_sha256}" "" "stock vendor_boot.img"
    verify_file "${stock}/vbmeta.img" "${stock_vbmeta_sha256}" "" "stock vbmeta.img"
    verify_file "${stock}/vbmeta_system.img" "${stock_vbmeta_system_sha256}" "" "stock vbmeta_system.img"
  fi
}

adb_one() { [[ -n "${ADB}" ]] && "${ADB}" devices | awk 'NR>1 && $2=="device" {print $1}'; }
fb_one() { "${FASTBOOT}" devices | awk '$2=="fastboot" {print $1}'; }

require_one_adb() {
  local -a list
  mapfile -t list < <(adb_one)
  [[ "${#list[@]}" -eq 1 ]] || die "expected exactly one adb device, found ${#list[@]}. Select one with ADB= or unplug the rest."
  printf '%s' "${list[0]}"
}

require_one_fb() {
  local -a list
  mapfile -t list < <(fb_one)
  [[ "${#list[@]}" -eq 1 ]] || die "expected exactly one fastboot device, found ${#list[@]}. A second device in fastboot is not this unit."
  printf '%s' "${list[0]}"
}

# fastboot prints getvar on stderr, and some versions prefix the name with
# "getvar:". Both forms are accepted.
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
    sleep 2
  done
  die "no fastboot device after 120 seconds"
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
    sleep 2
  done
  return 1
}

save_getvar_all() {
  all="${log}.getvar-all.$1"
  "${FASTBOOT}" -s "${fb}" getvar all >"${all}" 2>&1 || true
  [[ -s "${all}" ]] || die "fastboot getvar all wrote nothing; refusing to continue without the live metadata"
  say "saved ${all}"
}

part_size() {
  local name="$1" v
  v="$(sed -n -E "s/^(getvar:)?partition-size:${name}:[[:space:]]*//p" "${all}" | tail -n 1)"
  [[ -n "${v}" ]] || return 1
  [[ "${v}" =~ ^(0x)?[0-9a-fA-F]+$ ]] || return 1
  printf '%s' "$(( v ))"
}

check_android() {
  local s="$1" suffix display boot
  suffix="$("${ADB}" -s "${s}" shell getprop ro.boot.slot_suffix | tr -d '\r')"
  display="$("${ADB}" -s "${s}" shell getprop ro.build.display.id | tr -d '\r')"
  boot="$("${ADB}" -s "${s}" shell getprop sys.boot_completed | tr -d '\r')"
  [[ "${suffix}" == "_${slot}" ]] || \
    die "the running slot is '${suffix:-unknown}'; this release only writes slot ${slot}"
  case "${display}" in
    "${stock_display_id}"|"${lineage_display_id}") : ;;
    *) die "the running build is '${display}'; this release was measured on '${stock_display_id}' and '${lineage_display_id}'" ;;
  esac
  [[ "${boot}" == "1" ]] || die "Android has not finished booting (sys.boot_completed=${boot:-unset})"
  say "android: slot ${suffix}, build ${display}, boot completed"
}

check_battery() {
  local s="$1" dump level ac
  dump="$("${ADB}" -s "${s}" shell dumpsys battery | tr -d '\r')"
  level="$(printf '%s\n' "${dump}" | sed -n 's/^  level: //p' | tail -n 1)"
  ac="$(printf '%s\n' "${dump}" | sed -n 's/^  AC powered: //p' | tail -n 1)"
  [[ "${level}" =~ ^[0-9]+$ ]] || die "could not read the battery level"
  if [[ "${level}" -lt 30 ]]; then
    die "battery is at ${level}%; the stock update note for this OTA requires more than 30"
  fi
  if [[ "${ac}" != "true" ]]; then
    say "WARNING: not on AC power (battery ${level}%). A disconnect during the super changes is failure 3 in LINEAGE.md."
  else
    say "battery ${level}%, on AC"
  fi
}

check_bootloader() {
  local unlocked cur
  unlocked="$(fb_getvar unlocked)"
  cur="$(fb_getvar current-slot)"
  [[ "${unlocked}" == "yes" ]] || \
    die "fastboot getvar unlocked is '${unlocked:-unknown}'. Unlock first (UNLOCK.md); this script never unlocks."
  [[ "${cur}" == "${slot}" ]] || die "current-slot is '${cur:-unknown}'; this release only writes slot ${slot}"
  say "bootloader: unlocked, current-slot ${cur}"
}

check_fastbootd() {
  local userspace cur snapshot
  userspace="$(fb_getvar is-userspace)"
  [[ "${userspace}" == "yes" ]] || \
    die "fastboot is not in fastbootd (is-userspace='${userspace:-unset}'); logical partitions are not visible here"
  cur="$(fb_getvar current-slot)"
  [[ "${cur}" == "${slot}" ]] || die "current-slot is '${cur:-unknown}'; this release only writes slot ${slot}"
  snapshot="$(fb_getvar snapshot-update-status)"
  [[ "${snapshot}" == "${snapshot_update_status}" ]] || \
    die "snapshot-update-status is '${snapshot:-unset}', expected '${snapshot_update_status}'. A cow partition that is still an active snapshot is not a leftover."
  say "fastbootd: current-slot ${cur}, snapshot-update-status ${snapshot}"
}

# The super layout SETUP.md measured, proved from the live metadata rather
# than assumed. Anything unknown is a refusal, not a warning.
check_layout() {
  local p super used cow_sum free_now free_after cur_system need
  local -a parts found_cows
  mapfile -t parts < <(sed -n -E 's/^(getvar:)?partition-size:([^:]+):.*/\2/p' "${all}" | sort -u)
  [[ "${#parts[@]}" -gt 0 ]] || die "${all} lists no partitions"
  for p in "${parts[@]}"; do
    case "${p}" in
      *-cow) found_cows+=("${p}") ;;
    esac
    case "${p}" in
      *_b|*_b-cow)
        case " ${cows} ${logical_partitions} " in
          *" ${p} "*) : ;;
          *) die "getvar all lists ${p}, which this release does not know. The super layout is not the one SETUP.md measured." ;;
        esac ;;
    esac
  done
  local expected_sorted found_sorted
  expected_sorted="$(printf '%s\n' ${cows} | sort | tr '\n' ' ')"
  found_sorted="$(printf '%s\n' "${found_cows[@]+"${found_cows[@]}"}" | sort | tr '\n' ' ')"
  [[ "${expected_sorted}" == "${found_sorted}" ]] || \
    die "cow partitions are [${found_sorted}], expected [${expected_sorted}]"
  super="$(part_size super)" || die "getvar all has no partition-size:super"
  local v
  used=0
  for p in ${logical_partitions}; do
    v="$(part_size "${p}")" || die "getvar all has no usable partition-size:${p}"
    used=$(( used + v ))
  done
  cow_sum=0
  for p in ${cows}; do
    v="$(part_size "${p}")" || die "getvar all has no usable partition-size:${p}"
    cow_sum=$(( cow_sum + v ))
  done
  free_now=$(( super - used - cow_sum ))
  if [[ "${free_now}" -lt 0 ]]; then
    die "the logical partitions do not fit in super (${super} bytes); this is not the layout SETUP.md measured"
  fi
  free_after=$(( free_now + cow_sum ))
  cur_system="$(part_size system_b)" || die "getvar all has no partition-size:system_b"
  [[ "${cur_system}" == "${stock_system_img_bytes}" ]] || \
    die "system_b is ${cur_system} bytes; this release expects the stock ${stock_system_img_bytes} before the resize"
  need=$(( system_img_bytes - cur_system ))
  if [[ "${need}" -le 0 ]]; then
    die "system_b is already ${cur_system} bytes; there is nothing to grow"
  fi
  if [[ "${free_after}" -lt "${need}" ]]; then
    die "deleting the cow partitions frees ${free_after} bytes and system.img needs ${need}"
  fi
  say "layout: super ${super}, free now ${free_now}, free after the cow delete ${free_after}, system_b grows by ${need}"
}

fail_write() {
  say ""
  say "STOP. ${1} failed. Nothing was retried."
  say "The restore recipes are in LINEAGE.md; this log is ${log}."
  exit 1
}

fb_flash() {
  local phase="$1" part="$2" file="$3"
  case "${part}" in
    *_b) : ;;
    *) die "refusing to flash ${part}: every name must carry the explicit _b suffix" ;;
  esac
  case " ${bootloader_allow} ${fastbootd_allow} " in
    *" ${part} "*) : ;;
    *) die "refusing to flash ${part}: it is not on the allowlist" ;;
  esac
  if [[ "${phase}" == "bootloader" ]]; then
    case " ${bootloader_allow} " in *" ${part} "*) : ;; *) die "${part} is not writable from the bootloader fastboot" ;; esac
  else
    case " ${fastbootd_allow} " in *" ${part} "*) : ;; *) die "${part} is not writable from fastbootd" ;; esac
  fi
  say "flash ${part} <- $(basename "${file}")"
  "${FASTBOOT}" -s "${fb}" flash "${part}" "${file}" >>"${log}" 2>&1 || fail_write "fastboot flash ${part}"
}

fb_delete() {
  local part="$1"
  case " ${cows} " in
    *" ${part} "*) : ;;
    *) die "refusing to delete ${part}: it is not one of the six leftover cow partitions" ;;
  esac
  say "delete-logical-partition ${part}"
  "${FASTBOOT}" -s "${fb}" delete-logical-partition "${part}" >>"${log}" 2>&1 || fail_write "delete-logical-partition ${part}"
}

fb_resize_system() {
  local bytes="$1"
  say "resize-logical-partition system_b ${bytes}"
  "${FASTBOOT}" -s "${fb}" resize-logical-partition system_b "${bytes}" >>"${log}" 2>&1 || fail_write "resize-logical-partition system_b"
}

fb_reboot() {
  local target="$1"
  say "reboot ${target}"
  "${FASTBOOT}" -s "${fb}" reboot ${target:+"${target}"} >>"${log}" 2>&1 || fail_write "fastboot reboot ${target}"
  sleep 5
}

do_preflight() {
  say "-- preflight (read-only)"
  verify_images
  local s count
  count="$(adb_one | wc -l)"
  if [[ "${count}" -gt 1 ]]; then
    die "${count} adb devices are attached. Unplug the rest: adb and fastboot print different serials for one unit, so identity cannot be checked across them."
  fi
  s="$(adb_one | head -n 1 || true)"
  if [[ -n "${s}" ]]; then
    check_android "${s}"
    check_battery "${s}"
  else
    say "no adb device: the unit is already in fastboot, or Android is not booted"
    [[ "${battery_confirmed}" -eq 1 ]] || \
      die "the battery cannot be read from fastboot. Pass --battery-confirmed once you have checked it is above 30% and on AC."
  fi
  if [[ -n "$(fb_one)" ]]; then
    fb="$(require_one_fb)"
    if [[ "$(fb_getvar is-userspace)" == "yes" ]]; then
      check_fastbootd
      save_getvar_all fastbootd
      check_layout
    else
      check_bootloader
    fi
  fi
  say ""
  say "preflight passed. Nothing was written."
}

do_apply() {
  [[ "${wipe}" -eq 1 ]] || die "--apply erases userdata and metadata with 'fastboot -w'. Pass --wipe-userdata to say that is intended."
  say "-- apply"
  verify_images
  local s count
  count="$(adb_one | wc -l)"
  if [[ "${count}" -gt 1 ]]; then
    die "${count} adb devices are attached. Unplug the rest: adb and fastboot print different serials for one unit, so identity cannot be checked across them."
  fi
  s="$(adb_one | head -n 1 || true)"
  if [[ -n "${s}" ]]; then
    check_android "${s}"
    check_battery "${s}"
    say "rebooting to the bootloader"
    "${ADB}" -s "${s}" reboot bootloader >>"${log}" 2>&1 || die "adb reboot bootloader failed"
    sleep 5
  else
    [[ "${battery_confirmed}" -eq 1 ]] || \
      die "the battery cannot be read from fastboot. Pass --battery-confirmed once you have checked it is above 30% and on AC."
  fi
  wait_for_fb
  fb="$(require_one_fb)"
  check_bootloader
  save_getvar_all bootloader

  # Prove the super layout before the first write. fastbootd still comes from
  # the stock ramdisk at this point, so this is read-only: no partition is
  # touched, and a layout this release does not recognise stops the run with
  # nothing written at all. The 2026-12-09 flash entered fastbootd only after
  # vendor_boot_b had been written; entering it from the stock ramdisk is the
  # same command against the stock image, and was not exercised on that run.
  say "-- inspecting super from fastbootd before any write"
  fb_reboot fastboot
  wait_for_fb
  fb="$(require_one_fb)"
  check_fastbootd
  save_getvar_all fastbootd-before
  check_layout
  fb_reboot bootloader
  wait_for_fb
  fb="$(require_one_fb)"
  check_bootloader

  say ""
  say "About to write vendor_boot_b, vbmeta_system_b and vbmeta_b, then rewrite super."
  say "userdata and metadata are erased by 'fastboot -w'. There is no slot A to fall back to."
  fb_flash bootloader vendor_boot_b "${images}/vendor_boot_gsi.img"
  fb_flash bootloader vbmeta_system_b "${images}/vbmeta_system_disabled.img"
  fb_flash bootloader vbmeta_b "${images}/vbmeta_disabled.img"
  fb_reboot fastboot
  wait_for_fb
  fb="$(require_one_fb)"
  check_fastbootd
  save_getvar_all fastbootd
  check_layout
  local p
  for p in ${cows}; do
    fb_delete "${p}"
  done
  fb_resize_system "${system_img_bytes}"
  fb_flash fastbootd system_b "${images}/system.img"
  say "fastboot -w (erases userdata and metadata)"
  "${FASTBOOT}" -s "${fb}" -w >>"${log}" 2>&1 || fail_write "fastboot -w"
  fb_reboot ""
  say ""
  say "Flashed. Waiting for Android to come back so the soft keyboard can be fixed."
  if wait_for_android; then
    s="$(require_one_adb)"
    "${ADB}" -s "${s}" shell settings put secure show_ime_with_hard_keyboard 1 >>"${log}" 2>&1 || true
    "${ADB}" -s "${s}" shell ime enable com.android.inputmethod.latin/.LatinIME >>"${log}" 2>&1 || true
    "${ADB}" -s "${s}" shell ime set com.android.inputmethod.latin/.LatinIME >>"${log}" 2>&1 || true
    got="$("${ADB}" -s "${s}" shell settings get secure show_ime_with_hard_keyboard | tr -d '\r')"
    say "show_ime_with_hard_keyboard=${got:-unset}"
  else
    say "Android did not report sys.boot_completed=1 within five minutes. Run scripts/fix-soft-keyboard.sh once it does."
  fi
  say ""
  say "Next: patch this unit's stock init_boot in the Magisk app, flash it to init_boot_b only, grant com.android.shell, then run scripts/install-tweaks.sh."
}

do_restore() {
  if [[ "${wipe}" -eq 1 && "${keep}" -eq 1 ]]; then
    die "pass either --wipe-userdata or --keep-userdata, not both"
  fi
  if [[ "${wipe}" -eq 0 && "${keep}" -eq 0 ]]; then
    die "the restore changes what is on the device. Say what happens to userdata: --keep-userdata (the recipe in LINEAGE.md) or --wipe-userdata."
  fi
  say "-- restore stock"
  verify_images
  [[ -n "$(fb_one)" ]] || die "the restore runs from fastbootd. Put the unit in fastbootd ('fastboot reboot fastboot') and run this again."
  fb="$(require_one_fb)"
  check_fastbootd
  save_getvar_all fastbootd
  fb_resize_system "${stock_system_img_bytes}"
  fb_flash fastbootd system_b "${stock}/system.img"
  fb_reboot bootloader
  wait_for_fb
  fb="$(require_one_fb)"
  check_bootloader
  fb_flash bootloader vendor_boot_b "${stock}/vendor_boot.img"
  fb_flash bootloader vbmeta_system_b "${stock}/vbmeta_system.img"
  fb_flash bootloader vbmeta_b "${stock}/vbmeta.img"
  if [[ "${wipe}" -eq 1 ]]; then
    say "fastboot -w (erases userdata and metadata)"
    "${FASTBOOT}" -s "${fb}" -w >>"${log}" 2>&1 || fail_write "fastboot -w"
  fi
  fb_reboot ""
  say ""
  say "Stock images are back on slot ${slot}. The cow partitions were not recreated; stock booted without them."
}

case "${mode}" in
  verify-images) verify_images; say "images match release.lock" ;;
  preflight) do_preflight ;;
  apply) do_apply ;;
  restore-stock) do_restore ;;
esac
