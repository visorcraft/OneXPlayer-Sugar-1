#!/usr/bin/env bash
# Prove the refusals in flash-lineage.sh without a device.
#
# adb and fastboot are stubbed: ADB and FASTBOOT point at the two scripts this
# file writes into a temporary directory, so nothing here can reach a real
# unit. Each case asserts both the outcome and, where it matters, that not one
# write reached the stub.
#
# Usage: scripts/test-flash-lineage.sh

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

pass=0
fail=0
ok()   { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad()  { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

# --- the tree the script expects, with stand-in images and a matching lock ---
mkdir -p "${work}/scripts" "${work}/release" "${work}/bin" "${work}/images" "${work}/stock" "${work}/state"
cp "${here}/flash-lineage.sh" "${work}/scripts/"

truncate -s 400 "${work}/images/system.img"
truncate -s 10  "${work}/images/vendor_boot_gsi.img"
truncate -s 10  "${work}/images/vbmeta_disabled.img"
truncate -s 10  "${work}/images/vbmeta_system_disabled.img"
truncate -s 100 "${work}/stock/system.img"
truncate -s 10  "${work}/stock/vendor_boot.img"
truncate -s 10  "${work}/stock/vbmeta.img"
truncate -s 10  "${work}/stock/vbmeta_system.img"

sha() { sha256sum "$1" | cut -d' ' -f1; }

cat > "${work}/release/release.lock" <<EOF
stock_display_id=V1.0.10.8.CN.G
lineage_display_id="CP2A.260605.016 release-keys"
slot=b
system_img_sha256=$(sha "${work}/images/system.img")
system_img_bytes=400
vendor_boot_gsi_sha256=$(sha "${work}/images/vendor_boot_gsi.img")
vendor_boot_gsi_bytes=10
vbmeta_disabled_sha256=$(sha "${work}/images/vbmeta_disabled.img")
vbmeta_system_disabled_sha256=$(sha "${work}/images/vbmeta_system_disabled.img")
stock_system_img_sha256=$(sha "${work}/stock/system.img")
stock_system_img_bytes=100
stock_vendor_boot_sha256=$(sha "${work}/stock/vendor_boot.img")
stock_vbmeta_sha256=$(sha "${work}/stock/vbmeta.img")
stock_vbmeta_system_sha256=$(sha "${work}/stock/vbmeta_system.img")
logical_partitions="system_b vendor_b product_b system_ext_b vendor_dlkm_b system_dlkm_b odm_b"
cows="system_b-cow vendor_b-cow product_b-cow system_ext_b-cow system_dlkm_b-cow odm_b-cow"
snapshot_update_status=none
EOF

# --- stubs ---
cat > "${work}/bin/adb" <<'STUB'
#!/usr/bin/env bash
state="$STUB_STATE"
if [[ "${1:-}" == "-s" ]]; then shift 2; fi
cmd="${1:-}"; shift || true
mode="$(cat "${state}/mode" 2>/dev/null || echo none)"
case "${cmd}" in
  devices)
    echo "List of devices attached"
    if [[ "${mode}" == "android" ]]; then
      n="$(cat "${state}/adb_count" 2>/dev/null || echo 1)"
      for i in $(seq 1 "${n}"); do printf 'stubserial%s\tdevice\n' "${i}"; done
    fi
    ;;
  get-state) [[ "${mode}" == "android" ]] && echo device || exit 1 ;;
  shell)
    sub="${1:-}"; shift || true
    case "${sub}" in
      getprop) grep -m1 "^${1:-}=" "${state}/props" 2>/dev/null | cut -d= -f2- ;;
      dumpsys) cat "${state}/battery" ;;
      *) echo "$*" >> "${state}/adb-writes" ;;
    esac
    ;;
  reboot) echo "reboot $*" >> "${state}/adb-writes"; echo bootloader > "${state}/mode" ;;
  *) echo "stub adb: unhandled ${cmd} $*" >&2; exit 1 ;;
esac
STUB

cat > "${work}/bin/fastboot" <<'STUB'
#!/usr/bin/env bash
state="$STUB_STATE"
if [[ "${1:-}" == "-s" ]]; then shift 2; fi
cmd="${1:-}"; shift || true
mode="$(cat "${state}/mode" 2>/dev/null || echo none)"
case "${cmd}" in
  devices)
    if [[ "${mode}" == "bootloader" || "${mode}" == "fastbootd" ]]; then printf 'stubsn\tfastboot\n'; fi
    ;;
  getvar)
    name="${1:-}"
    if [[ "${name}" == "all" ]]; then cat "${state}/getvar-all"; exit 0; fi
    if [[ "${name}" == "is-userspace" ]]; then
      if [[ "${mode}" == "fastbootd" ]]; then echo "getvar:is-userspace: yes"; else echo "getvar:is-userspace: no"; fi
      exit 0
    fi
    v="$(grep -m1 "^${name}: " "${state}/vars" 2>/dev/null | sed "s/^${name}: //")"
    if [[ -n "${v}" ]]; then echo "getvar:${name}: ${v}"; else echo "getvar:${name} FAILED" >&2; exit 1; fi
    ;;
  flash) echo "flash $1 $(basename "$2")" >> "${state}/log"; echo OKAY ;;
  delete-logical-partition) echo "delete $1" >> "${state}/log"; echo OKAY ;;
  resize-logical-partition) echo "resize $1 $2" >> "${state}/log"; echo OKAY ;;
  -w) echo wipe >> "${state}/log"; echo OKAY ;;
  reboot)
    case "${1:-}" in
      fastboot) echo fastbootd > "${state}/mode" ;;
      bootloader) echo bootloader > "${state}/mode" ;;
      *) echo android > "${state}/mode" ;;
    esac
    echo "reboot ${1:-}" | sed 's/ *$//' >> "${state}/log"
    ;;
  *) echo "stub fastboot: unhandled ${cmd} $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${work}/bin/adb" "${work}/bin/fastboot"

# --- fixtures ---
reset_state() {
  rm -f "${work}/state"/*
  echo android > "${work}/state/mode"
  echo 1 > "${work}/state/adb_count"
  cat > "${work}/state/props" <<'PROPS'
ro.boot.slot_suffix=_b
ro.build.display.id=V1.0.10.8.CN.G
sys.boot_completed=1
PROPS
  cat > "${work}/state/battery" <<'BAT'
Current Battery Service state:
  AC powered: true
  level: 100
BAT
  cat > "${work}/state/vars" <<'VARS'
unlocked: yes
current-slot: b
is-userspace: no
snapshot-update-status: none
VARS
  cat > "${work}/state/getvar-all" <<'ALL'
getvar:unlocked: yes
getvar:current-slot: b
getvar:is-userspace: yes
getvar:snapshot-update-status: none
getvar:partition-size:super: 0x3e8
getvar:partition-size:system_b: 0x64
getvar:partition-size:vendor_b: 0xc8
getvar:partition-size:product_b: 0x64
getvar:partition-size:system_ext_b: 0x64
getvar:partition-size:vendor_dlkm_b: 0x32
getvar:partition-size:system_dlkm_b: 0x32
getvar:partition-size:odm_b: 0x32
getvar:partition-size:system_b-cow: 0x32
getvar:partition-size:vendor_b-cow: 0x32
getvar:partition-size:product_b-cow: 0x32
getvar:partition-size:system_ext_b-cow: 0x32
getvar:partition-size:system_dlkm_b-cow: 0x32
getvar:partition-size:odm_b-cow: 0x32
ALL
}

run() {
  STUB_STATE="${work}/state" ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" \
    bash "${work}/scripts/flash-lineage.sh" "$@" >"${work}/out" 2>&1
}

refused() { # label, expected substring
  local label="$1" want="$2" rc=0
  run "${@:3}" || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    bad "${label}: exited 0, expected a refusal"
  elif ! grep -q "${want}" "${work}/out"; then
    bad "${label}: refused, but not with '${want}'"
    sed 's/^/      /' "${work}/out" | head -5
  else
    ok "${label}"
  fi
}

no_writes() {
  local label="$1" hits
  hits="$(grep -E '^(flash|delete|resize|wipe)' "${work}/state/log" 2>/dev/null || true)"
  if [[ -n "${hits}" ]]; then
    bad "${label}: a partition write reached the device"
    printf '%s\n' "${hits}" | sed 's/^/      /'
  else
    ok "${label}: no partition was written"
  fi
}

images=(--images "${work}/images" --stock "${work}/stock" --log "${work}/log")

# 1. A file that does not match the lock.
reset_state
printf 'x' >> "${work}/images/vbmeta_disabled.img"
refused "corrupt image is refused" "sha256" --verify-images "${images[@]}"
no_writes "corrupt image"
truncate -s 10 "${work}/images/vbmeta_disabled.img"

# 2. The wrong slot.
reset_state
sed -i 's/^ro.boot.slot_suffix=.*/ro.boot.slot_suffix=_a/' "${work}/state/props"
refused "slot A is refused" "only writes slot b" --preflight "${images[@]}"

# 3. A build this release was not measured on.
reset_state
sed -i 's/^ro.build.display.id=.*/ro.build.display.id=V1.0.10.4.CN.G/' "${work}/state/props"
refused "the Chinese build is refused" "measured on" --preflight "${images[@]}"

# 4. A flat battery.
reset_state
sed -i 's/^  level: .*/  level: 12/' "${work}/state/battery"
refused "a 12% battery is refused" "more than 30" --preflight "${images[@]}"

# 5. Two devices.
reset_state
echo 2 > "${work}/state/adb_count"
refused "two adb devices are refused" "adb devices are attached" --preflight "${images[@]}"

# 6. The wipe is not acknowledged.
reset_state
refused "apply without --wipe-userdata" "wipe-userdata" --apply "${images[@]}"
no_writes "apply without the wipe flag"

# 7. A locked bootloader.
reset_state
echo bootloader > "${work}/state/mode"
sed -i 's/^unlocked: .*/unlocked: no/' "${work}/state/vars"
refused "a locked bootloader is refused" "never unlocks" --apply "${images[@]}" --wipe-userdata --battery-confirmed
no_writes "locked bootloader"

# 8. An active snapshot.
reset_state
echo bootloader > "${work}/state/mode"
sed -i 's/^snapshot-update-status: .*/snapshot-update-status: merging/' "${work}/state/vars"
sed -i 's/^getvar:snapshot-update-status: .*/getvar:snapshot-update-status: merging/' "${work}/state/getvar-all"
refused "an active snapshot is refused" "not a leftover" --apply "${images[@]}" --wipe-userdata --battery-confirmed
no_writes "active snapshot"

# 9. A partition this release does not know.
reset_state
echo bootloader > "${work}/state/mode"
echo 'getvar:partition-size:vendor_dlkm_b-cow: 0x32' >> "${work}/state/getvar-all"
refused "an unknown partition is refused" "does not know" --apply "${images[@]}" --wipe-userdata --battery-confirmed
no_writes "unknown partition"

# 10. A cow partition that is missing.
reset_state
echo bootloader > "${work}/state/mode"
grep -v 'odm_b-cow' "${work}/state/getvar-all" > "${work}/state/tmp" && mv "${work}/state/tmp" "${work}/state/getvar-all"
refused "a missing cow partition is refused" "cow partitions are" --apply "${images[@]}" --wipe-userdata --battery-confirmed
no_writes "missing cow"

# 11. system_b is not the stock size.
reset_state
echo bootloader > "${work}/state/mode"
sed -i 's/^getvar:partition-size:system_b: .*/getvar:partition-size:system_b: 0x6e/' "${work}/state/getvar-all"
refused "a resized system_b is refused" "expects the stock" --apply "${images[@]}" --wipe-userdata --battery-confirmed
no_writes "resized system_b"

# 12. Preflight on a good unit writes nothing.
reset_state
if run --preflight "${images[@]}"; then ok "preflight passes on a good unit"; else bad "preflight failed on a good unit"; sed 's/^/      /' "${work}/out" | head -10; fi
no_writes "preflight"

# 13. The whole flash, and the exact writes it is allowed to make.
reset_state
if run --apply "${images[@]}" --wipe-userdata; then
  ok "apply completes on a good unit"
else
  bad "apply failed on a good unit"
  sed 's/^/      /' "${work}/out" | tail -20
fi
want="reboot fastboot
reboot bootloader
flash vendor_boot_b vendor_boot_gsi.img
flash vbmeta_system_b vbmeta_system_disabled.img
flash vbmeta_b vbmeta_disabled.img
reboot fastboot
delete system_b-cow
delete vendor_b-cow
delete product_b-cow
delete system_ext_b-cow
delete system_dlkm_b-cow
delete odm_b-cow
resize system_b 400
flash system_b system.img
wipe
reboot"
got="$(cat "${work}/state/log" 2>/dev/null || true)"
if [[ "${got}" == "${want}" ]]; then
  ok "apply writes exactly the allowlisted names, in order"
else
  bad "apply wrote something else"
  printf 'want:\n%s\ngot:\n%s\n' "${want}" "${got}" | sed 's/^/      /'
fi
if grep -q 'show_ime_with_hard_keyboard' "${work}/state/adb-writes" 2>/dev/null; then
  ok "the keyboard fix runs after the first boot"
else
  bad "the keyboard fix did not run"
fi

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
