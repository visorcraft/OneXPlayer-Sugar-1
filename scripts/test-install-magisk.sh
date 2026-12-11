#!/usr/bin/env bash
# Prove the Magisk install and restore guards without a device.
#
# ADB and FASTBOOT point only at the stubs written below. Every refusal checks
# both its diagnostic and that no fastboot flash command reached the stub.
#
# Usage: scripts/test-install-magisk.sh

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

pass=0
fail=0
ok()  { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

mkdir -p "${work}/scripts" "${work}/release" "${work}/bin" "${work}/stock" "${work}/fixtures"
cp "${here}/install-magisk.sh" "${work}/scripts/"

sha() { sha256sum "$1" | cut -d' ' -f1; }

truncate -s 8388608 "${work}/fixtures/stock.img"
printf 'ANDROID!' | dd of="${work}/fixtures/stock.img" bs=1 seek=0 conv=notrunc status=none
printf 'stock-sugar-1' | dd of="${work}/fixtures/stock.img" bs=1 seek=1024 conv=notrunc status=none
cp "${work}/fixtures/stock.img" "${work}/fixtures/patched.img"
printf 'magisk-patched' | dd of="${work}/fixtures/patched.img" bs=1 seek=1024 conv=notrunc status=none
truncate -s 64 "${work}/fixtures/magisk.apk"
printf 'Magisk 31.1 test fixture' | dd of="${work}/fixtures/magisk.apk" bs=1 seek=0 conv=notrunc status=none
cp "${work}/fixtures/stock.img" "${work}/stock/init_boot.img"

cat > "${work}/release/release.lock" <<EOF
lineage_display_id="CP2A.260605.016 release-keys"
slot=b
stock_init_boot_sha256=$(sha "${work}/fixtures/stock.img")
stock_init_boot_bytes=8388608
magisk_apk_sha256=$(sha "${work}/fixtures/magisk.apk")
magisk_apk_bytes=$(stat -c %s "${work}/fixtures/magisk.apk")
magisk_version_code=31100
EOF

cat > "${work}/bin/adb" <<'STUB'
#!/usr/bin/env bash
set -u
state="${STUB_STATE}"
printf 'adb %s\n' "$*" >> "${state}/adb.log"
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
  shell)
    sub="${1:-}"; shift || true
    case "${sub}" in
      getprop)
        grep -m1 "^${1:-}=" "${state}/props" 2>/dev/null | cut -d= -f2-
        ;;
      su)
        [[ "$(cat "${state}/root" 2>/dev/null || echo no)" == "yes" ]] || exit 1
        case "$*" in
          "-c id") echo "uid=0(root) gid=0(root) groups=0(root)" ;;
          "-c magisk -V") cat "${state}/magisk-version" ;;
          *) echo "stub adb: unhandled su $*" >&2; exit 1 ;;
        esac
        ;;
      pm)
        if [[ "$*" == "path com.topjohnwu.magisk" ]] && [[ "$(cat "${state}/apk-installed")" == "yes" ]]; then
          echo "package:/data/app/com.topjohnwu.magisk/base.apk"
        fi
        ;;
      sha256sum)
        remote="${1:-}"
        host="${state}/download/$(basename "${remote}")"
        [[ -f "${host}" ]] || exit 1
        printf '%s  %s\n' "$(sha256sum "${host}" | cut -d' ' -f1)" "${remote}"
        ;;
      ls)
        hosts="$(ls -1t "${state}/download"/magisk_patched-*.img 2>/dev/null)" || exit 1
        while IFS= read -r host; do
          printf '/sdcard/Download/%s\n' "$(basename "${host}")"
        done <<< "${hosts}"
        ;;
      input|wm)
        printf '%s %s\n' "${sub}" "$*" >> "${state}/adb-actions"
        ;;
      am)
        printf 'am %s\n' "$*" >> "${state}/adb-actions"
        ;;
      *) echo "stub adb: unhandled shell ${sub} $*" >&2; exit 1 ;;
    esac
    ;;
  install)
    printf 'install %s\n' "$*" >> "${state}/adb-actions"
    ;;
  push)
    src="$1"; dst="$2"
    printf 'push %s %s\n' "${src}" "${dst}" >> "${state}/adb-actions"
    cp "${src}" "${state}/download/$(basename "${dst}")"
    ;;
  pull)
    src="$1"; dst="$2"
    printf 'pull %s %s\n' "${src}" "${dst}" >> "${state}/adb-actions"
    cp "${state}/download/$(basename "${src}")" "${dst}"
    ;;
  reboot)
    printf 'reboot %s\n' "$*" >> "${state}/adb-actions"
    echo bootloader > "${state}/mode"
    ;;
  *) echo "stub adb: unhandled ${cmd} $*" >&2; exit 1 ;;
esac
STUB

cat > "${work}/bin/fastboot" <<'STUB'
#!/usr/bin/env bash
set -u
state="${STUB_STATE}"
printf 'fastboot %s\n' "$*" >> "${state}/fastboot.log"
if [[ "${1:-}" == "-s" ]]; then shift 2; fi
cmd="${1:-}"; shift || true
mode="$(cat "${state}/mode" 2>/dev/null || echo none)"
case "${cmd}" in
  devices)
    if [[ "${mode}" == "bootloader" || "${mode}" == "fastbootd" ]]; then
      n="$(cat "${state}/fb_count" 2>/dev/null || echo 1)"
      for i in $(seq 1 "${n}"); do printf 'stubsn%s\tfastboot\n' "${i}"; done
    elif [[ -f "${state}/mixed-fastboot" ]]; then
      printf 'otherserial\tfastboot\n'
    fi
    ;;
  getvar)
    name="${1:-}"
    v="$(grep -m1 "^${name}: " "${state}/vars" 2>/dev/null | sed "s/^${name}: //")"
    if [[ -n "${v}" ]]; then
      printf 'getvar:%s: %s\n' "${name}" "${v}" >&2
    else
      printf 'getvar:%s FAILED\n' "${name}" >&2
      exit 1
    fi
    ;;
  flash)
    printf 'flash %s %s\n' "$1" "$(basename "$2")" >> "${state}/flashes"
    echo OKAY
    ;;
  reboot)
    echo android > "${state}/mode"
    echo "reboot ${1:-}" >> "${state}/fastboot-actions"
    ;;
  *) echo "stub fastboot: unhandled ${cmd} $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${work}/bin/adb" "${work}/bin/fastboot"

reset_state() {
  rm -rf "${work}/state"
  mkdir -p "${work}/state/download"
  echo android > "${work}/state/mode"
  echo 1 > "${work}/state/adb_count"
  echo 1 > "${work}/state/fb_count"
  echo yes > "${work}/state/root"
  echo yes > "${work}/state/apk-installed"
  echo 31100 > "${work}/state/magisk-version"
  cat > "${work}/state/props" <<'PROPS'
ro.boot.slot_suffix=_b
ro.build.display.id=CP2A.260605.016 release-keys
sys.boot_completed=1
PROPS
  cat > "${work}/state/vars" <<'VARS'
unlocked: yes
current-slot: b
is-userspace: no
VARS
}

restore_stock() { cp "${work}/fixtures/stock.img" "${work}/stock/init_boot.img"; }

run() {
  STUB_STATE="${work}/state" ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" \
    WAIT_SLEEP="${TEST_WAIT_SLEEP:-0}" ROOT_WAIT_SECONDS=2 \
    bash "${work}/scripts/install-magisk.sh" "$@" >"${work}/out" 2>&1
}

no_flash() {
  local label="$1" hits
  hits="$(grep -E ' flash ' "${work}/state/fastboot.log" 2>/dev/null || true)"
  if [[ -n "${hits}" ]]; then
    bad "${label}: a flash command reached fastboot"
    printf '%s\n' "${hits}" | sed 's/^/      /'
  else
    ok "${label}: zero fastboot flash commands"
  fi
}

refused() {
  local label="$1" want="$2" rc=0
  run "${@:3}" || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    bad "${label}: exited 0, expected a refusal"
  elif ! grep -Fq "${want}" "${work}/out"; then
    bad "${label}: refused, but not with '${want}'"
    sed 's/^/      /' "${work}/out" | head -8
  else
    ok "${label}"
  fi
  no_flash "${label}"
}

succeeds() {
  local label="$1"
  if run "${@:2}"; then
    ok "${label}"
  else
    bad "${label}"
    sed 's/^/      /' "${work}/out" | tail -20
  fi
}

assert_output() {
  local label="$1" want="$2"
  if grep -Fq "${want}" "${work}/out"; then
    ok "${label}"
  else
    bad "${label}: missing '${want}'"
    sed 's/^/      /' "${work}/out" | tail -12
  fi
}

assert_flashes() {
  local label="$1" want="$2" got
  got="$(cat "${work}/state/flashes" 2>/dev/null || true)"
  if [[ "${got}" == "${want}" ]]; then
    ok "${label}"
  else
    bad "${label}"
    printf 'want: %s\ngot:  %s\n' "${want}" "${got}" | sed 's/^/      /'
  fi
}

common=(--stock "${work}/stock" --lock "${work}/release/release.lock" --log "${work}/install.log")

# 1. The verified restore image is mandatory before prepare can write anywhere.
reset_state
printf x >> "${work}/stock/init_boot.img"
refused "prepare refuses corrupt stock init_boot" "bytes" --prepare "${common[@]}"
restore_stock

# 2. APK installation requires the pinned digest, even when its size is right.
reset_state
cp "${work}/fixtures/magisk.apk" "${work}/wrong.apk"
printf X | dd of="${work}/wrong.apk" bs=1 seek=0 conv=notrunc status=none
refused "prepare refuses wrong Magisk APK digest" "sha256" --prepare "${common[@]}" --magisk-apk "${work}/wrong.apk"

# 3. Only the measured Lineage build on slot B is accepted.
reset_state
sed -i 's/^ro.build.display.id=.*/ro.build.display.id=wrong-build/' "${work}/state/props"
refused "prepare refuses wrong build" "running build" --prepare "${common[@]}"
reset_state
sed -i 's/^ro.boot.slot_suffix=.*/ro.boot.slot_suffix=_a/' "${work}/state/props"
refused "prepare refuses slot A" "only writes slot b" --prepare "${common[@]}"

# 4. Prepare stages the exact stock image and installs the verified APK.
reset_state
succeeds "prepare happy path" --prepare "${common[@]}" --magisk-apk "${work}/fixtures/magisk.apk"
assert_output "prepare prints patching instructions" "Select and Patch a File"
if grep -Fq 'push ' "${work}/state/adb-actions" && \
   grep -Fq '/sdcard/Download/sugar1-stock-init_boot.img' "${work}/state/adb-actions" && \
   [[ "$(sha "${work}/state/download/sugar1-stock-init_boot.img")" == "$(sha "${work}/fixtures/stock.img")" ]]; then
  ok "prepare pushes and verifies the pinned stock image"
else
  bad "prepare did not push the pinned stock image correctly"
fi
if grep -Fq 'install -r' "${work}/state/adb-actions"; then
  ok "prepare installs the verified Magisk APK"
else
  bad "prepare did not install the Magisk APK"
fi
if grep -Fq 'am start -n com.topjohnwu.magisk/.ui.MainActivity' "${work}/state/adb-actions"; then
  ok "prepare opens Magisk on the device"
else
  bad "prepare did not open Magisk on the device"
fi
no_flash "prepare happy path"

# 5-7. Patched-image structure and difference from stock precede fastboot use.
reset_state
truncate -s 1024 "${work}/small.img"
refused "flash-patched refuses wrong size" "bytes" --flash-patched "${common[@]}" --patched "${work}/small.img"
reset_state
cp "${work}/release/release.lock" "${work}/release/wrong-size.lock"
sed -i 's/^stock_init_boot_bytes=.*/stock_init_boot_bytes=1024/' "${work}/release/wrong-size.lock"
refused "lock override cannot change the fixed init_boot size" "exactly 8388608" --flash-patched --stock "${work}/stock" --lock "${work}/release/wrong-size.lock" --log "${work}/install.log" --patched "${work}/fixtures/patched.img"
reset_state
cp "${work}/fixtures/patched.img" "${work}/bad-magic.img"
printf 'XXXXXXXX' | dd of="${work}/bad-magic.img" bs=1 seek=0 conv=notrunc status=none
refused "flash-patched refuses missing Android magic" "ANDROID!" --flash-patched "${common[@]}" --patched "${work}/bad-magic.img"
reset_state
refused "flash-patched refuses unpatched stock" "unpatched stock" --flash-patched "${common[@]}" --patched "${work}/fixtures/stock.img"

# 8-11. Every bootloader safety gate and device-count check precedes writes.
reset_state
echo bootloader > "${work}/state/mode"
sed -i 's/^unlocked: .*/unlocked: no/' "${work}/state/vars"
refused "flash-patched refuses locked bootloader" "never unlocks" --flash-patched "${common[@]}" --patched "${work}/fixtures/patched.img"
reset_state
echo bootloader > "${work}/state/mode"
sed -i 's/^current-slot: .*/current-slot: a/' "${work}/state/vars"
refused "flash-patched refuses current slot A" "only writes slot b" --flash-patched "${common[@]}" --patched "${work}/fixtures/patched.img"
reset_state
echo fastbootd > "${work}/state/mode"
sed -i 's/^is-userspace: .*/is-userspace: yes/' "${work}/state/vars"
refused "flash-patched refuses fastbootd" "bootloader fastboot" --flash-patched "${common[@]}" --patched "${work}/fixtures/patched.img"
reset_state
echo bootloader > "${work}/state/mode"
echo 2 > "${work}/state/fb_count"
refused "flash-patched refuses two fastboot devices" "exactly one fastboot device" --flash-patched "${common[@]}" --patched "${work}/fixtures/patched.img"
reset_state
touch "${work}/state/mixed-fastboot"
refused "flash-patched refuses simultaneous ADB and fastboot devices" "simultaneous ADB and fastboot" --flash-patched "${common[@]}" --patched "${work}/fixtures/patched.img"

# 12. Both patched-image sources write exactly one permitted partition.
reset_state
succeeds "flash-patched host-file happy path" --flash-patched "${common[@]}" --patched "${work}/fixtures/patched.img" --wait-root
assert_flashes "host patched image flashes only init_boot_b" "flash init_boot_b patched.img"
assert_output "post-flash shell root instructions" "com.android.shell"
if grep -Fq 'am start -n com.topjohnwu.magisk/.ui.MainActivity' "${work}/state/adb-actions"; then
  ok "flash-patched opens Magisk after reboot for root grant"
else
  bad "flash-patched did not open Magisk after reboot"
fi
if grep -Eq ' (set_active|lock|unlock|boot)( |$)' "${work}/state/fastboot.log"; then
  bad "host happy path issued a forbidden slot, lock, or boot command"
else
  ok "host happy path never switches slots, locks, unlocks, or boots an image"
fi
reset_state
cp "${work}/fixtures/patched.img" "${work}/state/download/magisk_patched-older.img"
cp "${work}/fixtures/patched.img" "${work}/state/download/magisk_patched-newest.img"
printf newest | dd of="${work}/state/download/magisk_patched-newest.img" bs=1 seek=2048 conv=notrunc status=none
touch -t 202601010000 "${work}/state/download/magisk_patched-older.img"
touch -t 202612010000 "${work}/state/download/magisk_patched-newest.img"
succeeds "flash-patched auto-pull happy path" --flash-patched "${common[@]}"
assert_flashes "auto-pulled image flashes only init_boot_b" "flash init_boot_b init_boot_b-magisk-patched.img"
if [[ "$(sha "${work}/stock/init_boot_b-magisk-patched.img")" == "$(sha "${work}/state/download/magisk_patched-newest.img")" ]]; then
  ok "auto-pull selects the newest patched image and saves it after verification"
else
  bad "auto-pull did not save the newest verified patched image"
fi
if grep -Eq ' (set_active|lock|unlock|boot)( |$)' "${work}/state/fastboot.log"; then
  bad "auto-pull happy path issued a forbidden slot, lock, or boot command"
else
  ok "auto-pull happy path never switches slots, locks, unlocks, or boots an image"
fi

# 13-14. Restore has the same verified-image precondition and single write.
reset_state
printf x >> "${work}/stock/init_boot.img"
refused "restore-stock refuses corrupt stock image" "bytes" --restore-stock "${common[@]}"
restore_stock
reset_state
echo none > "${work}/state/mode"
TEST_WAIT_SLEEP=0.01 refused "decimal polling interval gets a clean timeout" "after 60 polling intervals" --restore-stock "${common[@]}"
reset_state
succeeds "restore-stock happy path" --restore-stock "${common[@]}"
assert_flashes "restore flashes only stock init_boot_b" "flash init_boot_b init_boot.img"

# 15. Check requires both shell root and the pinned Magisk daemon version.
reset_state
succeeds "check accepts root and Magisk 31100" --check --lock "${work}/release/release.lock" --log "${work}/install.log"
assert_output "check reports root and Magisk version" "Magisk 31100"
reset_state
echo no > "${work}/state/root"
refused "check refuses when shell is not root" "root is not granted" --check --lock "${work}/release/release.lock" --log "${work}/install.log"
assert_output "check distinguishes installed APK from missing root grant" "Magisk APK is installed"
reset_state
echo no > "${work}/state/root"
echo no > "${work}/state/apk-installed"
refused "check reports missing APK and missing root" "Magisk APK is not installed" --check --lock "${work}/release/release.lock" --log "${work}/install.log"
reset_state
echo 31000 > "${work}/state/magisk-version"
refused "check refuses an old Magisk version" "at least 31100" --check --lock "${work}/release/release.lock" --log "${work}/install.log"

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
