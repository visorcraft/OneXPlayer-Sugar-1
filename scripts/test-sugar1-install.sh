#!/usr/bin/env bash
# Exercise the public installer with synthetic releases and stub devices.
# No test uses a network listener, a real adb/fastboot binary, or a real device.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

command -v minisign >/dev/null 2>&1 || {
  echo "minisign is not installed, so this suite cannot run." >&2
  exit 1
}
command -v curl >/dev/null 2>&1 || {
  echo "curl is not installed, so this suite cannot run." >&2
  exit 1
}

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

mkdir -p "${work}/repo/scripts" "${work}/repo/release" "${work}/publish" "${work}/bin"
cp "${here}/fetch-release.sh" "${here}/sugar1-install.sh" \
  "${here}/verify-release.sh" "${work}/repo/scripts/"
repo="${work}/repo"
out="${work}/output"
writes="${work}/device-writes"
commands="${work}/device-commands"
check_log="${work}/tweaks-check"

sha() { sha256sum "$1" | cut -d' ' -f1; }

printf 'alpha release bytes\n' > "${work}/publish/alpha.zip"
printf 'beta release bytes\n' > "${work}/publish/beta.zip"
printf 'application release bytes\n' > "${work}/publish/app.apk"
printf 'synthetic gsi archive payload\n' > "${work}/publish/test-gsi.tar.gz"
printf 'synthetic magisk apk payload\n' > "${work}/publish/Magisk-v31.1.apk"
cat > "${repo}/release/release.lock" <<EOF
release_id=sugar1-test-release
stock_display_id=V1.0.10.8.CN.G
lineage_display_id="CP2A.260605.016 release-keys"
slot=b
stock_init_boot_bytes=8388608
gsi_archive_name=test-gsi.tar.gz
gsi_archive_url=file://${work}/publish/test-gsi.tar.gz
gsi_archive_sha256=$(sha "${work}/publish/test-gsi.tar.gz")
gsi_archive_bytes=$(stat -c %s "${work}/publish/test-gsi.tar.gz")
magisk_apk_name=Magisk-v31.1.apk
magisk_apk_url=file://${work}/publish/Magisk-v31.1.apk
magisk_apk_sha256=$(sha "${work}/publish/Magisk-v31.1.apk")
magisk_apk_bytes=$(stat -c %s "${work}/publish/Magisk-v31.1.apk")
driver_a_zip=alpha.zip
driver_a_sha256=$(sha "${work}/publish/alpha.zip")
driver_b_zip=beta.zip
driver_b_sha256=$(sha "${work}/publish/beta.zip")
toolbox_apk_zip=app.apk
toolbox_apk_sha256=$(sha "${work}/publish/app.apk")
EOF
{
  printf '# release_id=sugar1-test-release\n'
  for name in alpha.zip beta.zip app.apk; do
    printf '%s  %s\n' "$(sha "${work}/publish/${name}")" "${name}"
  done
} > "${work}/publish/SHA256SUMS"
minisign -G -E -W -s "${work}/throwaway.key" -p "${repo}/release/minisign.pub" >/dev/null 2>&1
minisign -Sm "${work}/publish/SHA256SUMS" -s "${work}/throwaway.key" -l \
  -x "${work}/publish/SHA256SUMS.minisig" >/dev/null 2>&1

cat > "${work}/bin/adb" <<'STUB'
#!/usr/bin/env bash
set -u
printf 'adb %s\n' "$*" >> "${STUB_COMMANDS}"
args=("$@")
for arg in "$@"; do
  case "${arg}" in
    reboot|install|push|uninstall)
      printf 'adb %s\n' "$*" >> "${STUB_WRITES}"
      exit 99
      ;;
  esac
done
if [[ " $* " == *" shell settings put "* || " $* " == *" shell ime enable "* || " $* " == *" shell ime set "* ]]; then
  printf 'adb %s\n' "$*" >> "${STUB_WRITES}"
  exit 99
fi
if [[ "${1:-}" == "devices" ]]; then
  printf 'List of devices attached\n'
  if [[ "${STUB_DEVICE:-none}" == "adb" ]]; then
    printf 'sugar1-stub\tdevice\n'
  fi
  printf '\n'
  exit 0
fi
joined=" $* "
case "${joined}" in
  *" shell getprop ro.build.display.id "*)
    printf '%s\n' "${STUB_DISPLAY:-}"
    ;;
  *" shell getprop ro.boot.slot_suffix "*)
    printf '%s\n' "${STUB_SLOT:-_b}"
    ;;
  *" shell getprop sys.oem_unlock_allowed "*)
    printf '%s\n' "${STUB_OEM:-0}"
    ;;
  *" shell getprop sys.boot_completed "*)
    printf '%s\n' "${STUB_BOOT:-1}"
    ;;
  *" shell su -c id "*)
    if [[ "${STUB_ROOT:-0}" == "1" ]]; then
      printf 'uid=0(root) gid=0(root) groups=0(root)\n'
    else
      printf 'uid=2000(shell) gid=2000(shell)\n'
    fi
    ;;
  *" shell pm path com.topjohnwu.magisk "*)
    if [[ "${STUB_MAGISK_APK:-0}" == "1" ]]; then
      printf 'package:/data/app/com.topjohnwu.magisk/base.apk\n'
    fi
    ;;
  *" shell ls -1t /sdcard/Download/magisk_patched-*.img "*)
    if [[ -n "${STUB_DL_DIR:-}" && -d "${STUB_DL_DIR}" ]]; then
      if [[ -n "${STUB_CREATE_PATCHED_ON_POLL:-}" && ! -f "${STUB_DL_DIR}/${STUB_CREATE_PATCHED_ON_POLL}" ]]; then
        count_file="${STUB_DL_DIR}/.polls"
        polls=0
        [[ -f "${count_file}" ]] && polls="$(cat "${count_file}")"
        polls=$(( polls + 1 ))
        printf '%s\n' "${polls}" > "${count_file}"
        if [[ "${polls}" -ge 2 ]]; then
          truncate -s 8388608 "${STUB_DL_DIR}/${STUB_CREATE_PATCHED_ON_POLL}"
        fi
      fi
      hosts="$(ls -1t "${STUB_DL_DIR}"/magisk_patched-*.img 2>/dev/null || true)"
      if [[ -n "${hosts}" ]]; then
        while IFS= read -r host; do
          printf '/sdcard/Download/%s\n' "$(basename "${host}")"
        done <<< "${hosts}"
      fi
    fi
    ;;
  *" shell stat -c %s /sdcard/Download/"*)
    remote="${args[-1]}"
    if [[ -n "${STUB_DL_DIR:-}" && -f "${STUB_DL_DIR}/$(basename "${remote}")" ]]; then
      stat -c %s "${STUB_DL_DIR}/$(basename "${remote}")"
    else
      exit 1
    fi
    ;;
  *)
    printf 'unexpected stub adb command: %s\n' "$*" >&2
    exit 97
    ;;
esac
STUB

cat > "${work}/bin/fastboot" <<'STUB'
#!/usr/bin/env bash
set -u
printf 'fastboot %s\n' "$*" >> "${STUB_COMMANDS}"
for arg in "$@"; do
  case "${arg}" in
    flash|reboot|oem|set_active|delete-logical-partition|resize-logical-partition|-w)
      printf 'fastboot %s\n' "$*" >> "${STUB_WRITES}"
      exit 99
      ;;
  esac
done
if [[ "${1:-}" == "devices" ]]; then
  if [[ "${STUB_DEVICE:-none}" == "fastboot" ]]; then
    printf 'sugar1-stub\tfastboot\n'
  fi
  exit 0
fi
if [[ " $* " == *" flashing get_unlock_ability "* ]]; then
  printf '(bootloader) get_unlock_ability: %s\n' "${STUB_UNLOCK_ABILITY:-1}" >&2
  exit 0
fi
name=""
for ((i = 1; i <= $#; i++)); do
  if [[ "${!i}" == "getvar" ]]; then
    j=$(( i + 1 ))
    name="${!j}"
  fi
done
case "${name}" in
  is-userspace) value="${STUB_USERSPACE:-no}" ;;
  unlocked) value="${STUB_UNLOCKED:-no}" ;;
  current-slot) value="${STUB_CURRENT_SLOT:-b}" ;;
  slot-unbootable:a) value="${STUB_SLOT_A_UNBOOTABLE:-no}" ;;
  ufsno) value="${STUB_UFSNO:-12345}" ;;
  *) value="" ;;
esac
printf '%s: %s\n' "${name}" "${value}" >&2
STUB
chmod 755 "${work}/bin/adb" "${work}/bin/fastboot"

cat > "${repo}/scripts/install-tweaks.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" > "${STUB_TWEAKS_CHECK}"
[[ "${1:-}" == "--check" ]]
printf '%s\n' \
  'guard    daemon   running' \
  'panels   both on (physicalPort=131 physicalPort=132; 2 displays, all committed ON)' \
  'module   sugar-thermal-guard present' \
  'module   sugar-device-identity present (version v1.0)' \
  'identity ONEXSUGAR SUGAR 1' \
  'module   adreno-xiaomi14 present' \
  'module   adreno-v886 present' \
  'module   sugar-toolbox-helper present' \
  'module   sugar-display present' \
  'module   sugar-widevine-l3 present' \
  'widevine L3 registered (android.hardware.drm.IDrmFactory/widevine)' \
  'app      com.visorcraft.sugar1toolbox installed' \
  'launcher com.visorcraft.ghostgalleon installed' \
  'home     com.visorcraft.ghostgalleon'
STUB
chmod 755 "${repo}/scripts/install-tweaks.sh"

assert_contains() { # label, file, fixed string
  local label="$1" file="$2" want="$3"
  if grep -Fq -- "${want}" "${file}"; then
    ok "${label}"
  else
    bad "${label}: missing '${want}'"
    sed 's/^/      /' "${file}" | tail -12
  fi
}

assert_zero_writes() { # label
  local label="$1"
  if [[ ! -s "${writes}" ]]; then
    ok "${label}: zero device writes"
  else
    bad "${label}: device writes occurred"
    sed 's/^/      /' "${writes}"
  fi
  if ! grep -Fq ' oem unlock' "${commands}" 2>/dev/null; then
    ok "${label}: zero unlock commands"
  else
    bad "${label}: an unlock command reached fastboot"
  fi
}

run_fetch() { # output directory, base URL
  local destination="$1" base="$2"
  rc=0
  bash "${repo}/scripts/fetch-release.sh" "${destination}" --base-url "${base}" \
    > "${out}" 2>&1 || rc=$?
}

# 1. A complete local file:// release downloads and verifies.
: > "${writes}"
: > "${commands}"
run_fetch "${work}/download-ok" "file://${work}/publish"
if [[ "${rc}" -eq 0 ]] && [[ -f "${work}/download-ok/alpha.zip" ]] && \
   [[ -f "${work}/download-ok/beta.zip" ]] && [[ -f "${work}/download-ok/app.apk" ]] && \
   [[ -f "${work}/download-ok/SHA256SUMS" ]] && [[ -f "${work}/download-ok/SHA256SUMS.minisig" ]]; then
  ok "fetch downloads every pinned artifact and manifest from file://"
else
  bad "complete file:// fetch failed"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "fetch verifies the signed release" "${out}" "3 file(s) verified"

# 2. Changed bytes cannot pass even though the signed manifest is present.
cp "${work}/publish/alpha.zip" "${work}/alpha.good"
printf 'tampered\n' >> "${work}/publish/alpha.zip"
run_fetch "${work}/download-tampered" "file://${work}/publish"
mv "${work}/alpha.good" "${work}/publish/alpha.zip"
if [[ "${rc}" -ne 0 ]]; then
  ok "fetch refuses a tampered artifact"
else
  bad "fetch accepted a tampered artifact"
fi
assert_contains "tampering fails digest verification" "${out}" "sha256"

# 3. A missing signature is a download failure and cannot be bypassed.
mv "${work}/publish/SHA256SUMS.minisig" "${work}/SHA256SUMS.minisig.saved"
run_fetch "${work}/download-unsigned" "file://${work}/publish"
mv "${work}/SHA256SUMS.minisig.saved" "${work}/publish/SHA256SUMS.minisig"
if [[ "${rc}" -ne 0 ]]; then
  ok "fetch refuses a missing signature"
else
  bad "fetch accepted a release without a signature"
fi
assert_contains "missing signature is STOPPED" "${out}" "STOPPED:"

run_adb_doctor() { # label, display, slot, oem, root, magisk apk
  local label="$1" display="$2" slot="$3" oem="$4" root="$5" apk="$6"
  : > "${writes}"
  : > "${commands}"
  rm -f "${check_log}"
  rc=0
  env ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" \
    STUB_DEVICE=adb STUB_DISPLAY="${display}" STUB_SLOT="${slot}" \
    STUB_OEM="${oem}" STUB_ROOT="${root}" STUB_MAGISK_APK="${apk}" \
    STUB_COMMANDS="${commands}" STUB_WRITES="${writes}" STUB_TWEAKS_CHECK="${check_log}" \
    bash "${repo}/scripts/sugar1-install.sh" --doctor --workdir "${work}/workdir" \
    > "${out}" 2>&1 || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    ok "${label}: doctor exits 0"
  else
    bad "${label}: doctor exited ${rc}"
    sed 's/^/      /' "${out}" | tail -12
  fi
  assert_zero_writes "${label}"
}

run_fastboot_doctor() { # label, unlocked, slot
  local label="$1" unlocked="$2" slot="$3"
  : > "${writes}"
  : > "${commands}"
  rc=0
  env ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" \
    STUB_DEVICE=fastboot STUB_UNLOCKED="${unlocked}" STUB_CURRENT_SLOT="${slot}" \
    STUB_COMMANDS="${commands}" STUB_WRITES="${writes}" STUB_TWEAKS_CHECK="${check_log}" \
    bash "${repo}/scripts/sugar1-install.sh" --doctor --workdir "${work}/prepared" \
    > "${out}" 2>&1 || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    ok "${label}: doctor exits 0"
  else
    bad "${label}: doctor exited ${rc}"
    sed 's/^/      /' "${out}" | tail -12
  fi
  assert_zero_writes "${label}"
}

mkdir -p "${work}/prepared/images" "${work}/prepared/stock"
for name in system.img vendor_boot_gsi.img vbmeta_disabled.img vbmeta_system_disabled.img; do
  : > "${work}/prepared/images/${name}"
done

# 4-5. Stock Android explains both OEM unlocking states.
run_adb_doctor "stock with OEM unlock off" "V1.0.10.8.CN.G" "_b" 0 0 0
assert_contains "stock Android 14 is detected" "${out}" "Stock Android 14 detected on slot _b"
assert_contains "OEM unlocking must be enabled" "${out}" "Developer Options -> OEM unlocking"

run_adb_doctor "stock with OEM unlock on" "V1.0.10.8.CN.G" "_b" 1 0 0
assert_contains "OEM-ready stock points to bootloader" "${out}" "adb reboot bootloader"
assert_contains "OEM-ready stock points to unlock-check" "${out}" "--unlock-check"

# 6-7. Bootloader state gives manual guidance only.
run_fastboot_doctor "locked slot B" no b
assert_contains "locked slot B prints exact manual unlock" "${out}" "fastboot oem unlock 12345sxyd"
assert_contains "locked slot B explains confirmation keys" "${out}" "Volume"

run_fastboot_doctor "unlocked slot B" yes b
assert_contains "unlocked prepared slot B suggests flash" "${out}" "--flash --workdir ${work}/prepared"

# 8-9. Lineage root state selects Magisk or post-install checks.
run_adb_doctor "Lineage without root" "CP2A.260605.016 release-keys" "_b" 1 0 1
assert_contains "Lineage without root suggests Magisk" "${out}" "--magisk --workdir ${work}/workdir"
assert_contains "Magisk APK state is distinguished" "${out}" "Magisk APK is installed"

run_adb_doctor "Lineage with root" "CP2A.260605.016 release-keys" "_b" 1 1 1
assert_contains "rooted Lineage runs read-only tweaks check" "${check_log}" "--check"
assert_contains "rooted healthy Lineage is reported" "${out}" "healthy"

# 10-11. Unknown builds and slot A are loud refusals in the guidance.
run_adb_doctor "unknown Android build" "unmeasured-build" "_b" 1 0 0
assert_contains "unknown build warning" "${out}" "WARNING: unmeasured build"

run_adb_doctor "Android on slot A" "V1.0.10.8.CN.G" "_a" 1 0 0
assert_contains "slot A warning" "${out}" "WARNING: slot _a"
assert_contains "slot A guidance names supported slot" "${out}" "only slot _b is supported"

run_unlock_check() { # label, unlocked, slot, ability
  local label="$1" unlocked="$2" slot="$3" ability="$4"
  : > "${writes}"
  : > "${commands}"
  rc=0
  env ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" \
    STUB_DEVICE=fastboot STUB_UNLOCKED="${unlocked}" STUB_CURRENT_SLOT="${slot}" \
    STUB_UNLOCK_ABILITY="${ability}" STUB_COMMANDS="${commands}" STUB_WRITES="${writes}" \
    STUB_TWEAKS_CHECK="${check_log}" \
    bash "${repo}/scripts/sugar1-install.sh" --unlock-check > "${out}" 2>&1 || rc=$?
  assert_zero_writes "${label}"
}

# 12. A locked, eligible slot B prints the manual command and writes nothing.
run_unlock_check "eligible locked slot B" no b 1
if [[ "${rc}" -eq 0 ]]; then
  ok "unlock-check accepts an eligible locked slot B"
else
  bad "unlock-check refused an eligible locked slot B"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "unlock-check prints exact unlock command" "${out}" "fastboot oem unlock 12345sxyd"
assert_contains "unlock-check prints key instructions" "${out}" "Power"

# 13. Slot A is refused before any write.
run_unlock_check "unlock-check slot A" no a 1
if [[ "${rc}" -ne 0 ]]; then
  ok "unlock-check refuses slot A"
else
  bad "unlock-check accepted slot A"
fi
assert_contains "slot A refusal is explicit" "${out}" "only slot b"

# 14. Android's unlock ability bit is mandatory.
run_unlock_check "unlock ability disabled" no b 0
if [[ "${rc}" -ne 0 ]]; then
  ok "unlock-check refuses get_unlock_ability=0"
else
  bad "unlock-check accepted get_unlock_ability=0"
fi
assert_contains "unlock ability refusal names OEM unlocking" "${out}" "OEM unlocking"

# 15. Already unlocked means stop, with a wipe reminder.
run_unlock_check "already unlocked" yes b 1
if [[ "${rc}" -eq 0 ]]; then
  ok "unlock-check safely accepts an already-unlocked device"
else
  bad "unlock-check failed on an already-unlocked device"
fi
assert_contains "already unlocked says do not repeat" "${out}" "do NOT unlock again"
assert_contains "already unlocked repeats wipe warning" "${out}" "wipes userdata"

# 16-17. unlock-check gives clear guidance when attached in Android ADB mode.
run_adb_unlock_check() { # label, oem
  local label="$1" oem="$2"
  : > "${writes}"
  : > "${commands}"
  rc=0
  env ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" \
    STUB_DEVICE=adb STUB_DISPLAY="V1.0.10.8.CN.G" STUB_SLOT="_b" STUB_OEM="${oem}" \
    STUB_COMMANDS="${commands}" STUB_WRITES="${writes}" STUB_TWEAKS_CHECK="${check_log}" \
    bash "${repo}/scripts/sugar1-install.sh" --unlock-check > "${out}" 2>&1 || rc=$?
  assert_zero_writes "${label}"
}
run_adb_unlock_check "unlock-check in Android with OEM off" 0
if [[ "${rc}" -ne 0 ]]; then
  ok "unlock-check in Android (OEM off) refuses cleanly"
else
  bad "unlock-check in Android (OEM off) should fail"
fi
assert_contains "unlock-check in Android (OEM off) tells user to enable OEM unlocking" "${out}" "OEM unlocking is OFF"

run_adb_unlock_check "unlock-check in Android with OEM on" 1
if [[ "${rc}" -ne 0 ]]; then
  ok "unlock-check in Android (OEM on) refuses cleanly"
else
  bad "unlock-check in Android (OEM on) should fail"
fi
assert_contains "unlock-check in Android (OEM on) tells user to reboot bootloader" "${out}" "adb reboot bootloader"

# 18-19. --prepare auto-downloads & verifies GSI when --gsi is omitted.
prep_log="${work}/prepare.log"
cat > "${repo}/scripts/prepare-images.sh" <<STUB
#!/usr/bin/env bash
printf 'prepare-images %s\n' "\$*" >> "${prep_log}"
STUB
cat > "${repo}/scripts/flash-lineage.sh" <<STUB
#!/usr/bin/env bash
printf 'flash-lineage %s\n' "\$*" >> "${prep_log}"
STUB
chmod +x "${repo}/scripts/prepare-images.sh" "${repo}/scripts/flash-lineage.sh"
printf 'ota stub\n' > "${work}/stub-ota.zip"

: > "${prep_log}"
if bash "${repo}/scripts/sugar1-install.sh" --prepare --ota "${work}/stub-ota.zip" \
     --workdir "${work}/prep-wd" > "${out}" 2>&1; then
  ok "prepare auto-downloads and verifies pinned GSI when --gsi is omitted"
else
  bad "prepare failed to auto-download pinned GSI"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "prepare records downloaded GSI in prepare-images call" "${prep_log}" "--gsi ${work}/prep-wd/downloads/test-gsi.tar.gz"
assert_contains "prepare runs flash-lineage --verify-images" "${prep_log}" "--verify-images"

# Second run reuses cached verified GSI.
if bash "${repo}/scripts/sugar1-install.sh" --prepare --ota "${work}/stub-ota.zip" \
     --workdir "${work}/prep-wd" > "${out}" 2>&1; then
  ok "prepare second run reuses cached verified GSI"
else
  bad "prepare second run failed"
fi
assert_contains "prepare reports cached GSI" "${out}" "cached  LineageOS 24 GSI"

# Tampered GSI download is refused before prepare-images.sh runs.
printf 'tampered gsi\n' > "${work}/bad-gsi.tar.gz"
: > "${prep_log}"
rc=0
GSI_URL="file://${work}/bad-gsi.tar.gz" \
  bash "${repo}/scripts/sugar1-install.sh" --prepare --ota "${work}/stub-ota.zip" \
    --workdir "${work}/prep-bad" > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]] && [[ ! -s "${prep_log}" ]]; then
  ok "tampered auto-downloaded GSI is refused before prepare-images.sh"
else
  bad "tampered auto-downloaded GSI was not refused cleanly"
  sed 's/^/      /' "${out}" | tail -12
fi

# 20-21. --magisk auto-skips when root is active, or downloads APK & auto-watches patched image.
magisk_log="${work}/magisk.log"
cat > "${repo}/scripts/install-magisk.sh" <<STUB
#!/usr/bin/env bash
printf 'install-magisk %s\n' "\$*" >> "${magisk_log}"
if [[ "\${1:-}" == "--check" ]]; then
  [[ "\${STUB_MAGISK_CHECK_OK:-0}" == "1" ]] && exit 0 || exit 1
fi
exit 0
STUB
chmod +x "${repo}/scripts/install-magisk.sh"
mkdir -p "${work}/magisk-wd/stock"

: > "${magisk_log}"
if env ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" STUB_DEVICE=adb \
     STUB_MAGISK_CHECK_OK=1 STUB_COMMANDS="${commands}" STUB_WRITES="${writes}" \
     bash "${repo}/scripts/sugar1-install.sh" --magisk --workdir "${work}/magisk-wd" > "${out}" 2>&1; then
  ok "magisk skips patching when shell root is already active"
else
  bad "magisk failed when shell root was already active"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "already-rooted magisk suggests tweaks" "${out}" "--tweaks"

dl_dir="${work}/device-dl"
mkdir -p "${dl_dir}"
truncate -s 8388608 "${dl_dir}/magisk_patched-stale.img"
: > "${magisk_log}"
if env ADB="${work}/bin/adb" FASTBOOT="${work}/bin/fastboot" STUB_DEVICE=adb \
     STUB_MAGISK_CHECK_OK=0 STUB_DL_DIR="${dl_dir}" \
     STUB_CREATE_PATCHED_ON_POLL="magisk_patched-fresh.img" \
     WAIT_SLEEP=0.05 PATCH_WAIT_SECONDS=5 \
     STUB_COMMANDS="${commands}" STUB_WRITES="${writes}" \
     bash "${repo}/scripts/sugar1-install.sh" --magisk --workdir "${work}/magisk-wd" > "${out}" 2>&1; then
  ok "magisk auto-downloads APK, ignores stale file, detects new patched image, and flashes"
else
  bad "magisk auto-download/auto-watch happy path failed"
  sed 's/^/      /' "${out}" | tail -15
fi
assert_contains "magisk downloaded verified APK" "${out}" "downloaded and verified Magisk APK"
assert_contains "magisk detected the newly created patched image" "${out}" "detected new patched image: /sdcard/Download/magisk_patched-fresh.img"
assert_contains "magisk passed downloaded APK to --prepare" "${magisk_log}" "--prepare --stock ${work}/magisk-wd/stock --magisk-apk ${work}/magisk-wd/downloads/Magisk-v31.1.apk"
assert_contains "magisk automatically invoked --flash-patched --wait-root" "${magisk_log}" "--flash-patched --stock ${work}/magisk-wd/stock --wait-root"

# 22. --tweaks fetches, verifies, and forwards --cache-dir / --no-gpu / --no-launcher / --no-widevine.
tweaks_args_log="${work}/tweaks-args.log"
cat > "${repo}/scripts/install-tweaks.sh" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" > "${tweaks_args_log}"
STUB
chmod 755 "${repo}/scripts/install-tweaks.sh"
if RELEASE_BASE_URL="file://${work}/publish" \
     bash "${repo}/scripts/sugar1-install.sh" --tweaks --no-gpu --no-launcher --no-widevine \
       --workdir "${work}/tweaks-wd" > "${out}" 2>&1; then
  ok "tweaks fetches verified release and invokes install-tweaks.sh"
else
  bad "tweaks failed with local file:// release"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "tweaks forwards --release-dir, --cache-dir, --no-gpu, --no-launcher, and --no-widevine" \
  "${tweaks_args_log}" "--release-dir ${work}/tweaks-wd/release --cache-dir ${work}/tweaks-wd/downloads --no-gpu --no-launcher --no-widevine"

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
