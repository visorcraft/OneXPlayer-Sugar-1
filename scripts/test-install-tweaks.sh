#!/usr/bin/env bash
# Exercise install-tweaks.sh against a stub adb and synthetic release artifacts.
# Never contacts a real device.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

pass=0
fail=0
ok()  { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

sha() { sha256sum "$1" | cut -d' ' -f1; }

mkdir -p "${work}/repo/scripts/thermal-guard" "${work}/repo/release" "${work}/bin"
cp "${here}/install-tweaks.sh" "${work}/repo/scripts/"
cat > "${work}/repo/scripts/thermal-guard/module.prop" <<'EOF'
id=sugar-thermal-guard
version=v1.4
versionCode=5
EOF

cat > "${work}/repo/scripts/install-thermal-guard.sh" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == "--check" ]]; then
  printf 'daemon   running (pid 1234)\n'
  exit 0
fi
printf 'guard installed\n'
STUB
chmod 755 "${work}/repo/scripts/install-thermal-guard.sh"

cat > "${work}/repo/scripts/install-widevine-l3.sh" <<'STUB'
#!/usr/bin/env bash
printf 'widevine %s\n' "$*" >> "${STUB_LOG}"
printf 'staged   sugar-widevine-l3\n'
STUB
chmod 755 "${work}/repo/scripts/install-widevine-l3.sh"

# Build a minimal valid Magisk module zip for the Toolbox helper.
mkdir -p "${work}/mod"
printf 'id=sugar-toolbox-helper\nversion=v26.12.9\n' > "${work}/mod/module.prop"
(cd "${work}/mod" && zip -q "${work}/repo/release/helper.zip" module.prop)
printf 'opengl\n' > "${work}/repo/release/opengl.zip"
printf 'vulkan\n' > "${work}/repo/release/vulkan.zip"
printf 'toolbox apk bytes\n' > "${work}/repo/release/toolbox.apk"
printf 'ghostgalleon apk bytes\n' > "${work}/repo/release/ghostgalleon.apk"

cat > "${work}/repo/release/release.lock" <<EOF
release_id=test-tweaks-r1
lineage_display_id="CP2A.260605.016 release-keys"
slot=b
magisk_version_code=31100
guard_version=v1.4
guard_version_code=5
gpu_opengl_zip=opengl.zip
gpu_opengl_sha256=$(sha "${work}/repo/release/opengl.zip")
gpu_vulkan_zip=vulkan.zip
gpu_vulkan_sha256=$(sha "${work}/repo/release/vulkan.zip")
toolbox_version=v26.12.9
toolbox_helper_module_zip=helper.zip
toolbox_helper_module_sha256=$(sha "${work}/repo/release/helper.zip")
toolbox_apk_zip=toolbox.apk
toolbox_apk_sha256=$(sha "${work}/repo/release/toolbox.apk")
launcher_version=v0.17.1
launcher_apk_zip=ghostgalleon.apk
launcher_apk_sha256=$(sha "${work}/repo/release/ghostgalleon.apk")
widevine_apex_name=widevine.apex
widevine_apex_url=file://${work}/repo/release/widevine.apex
widevine_apex_sha256=$(printf '0%.0s' {1..64})
widevine_apex_bytes=16
widevine_hal_sha256=$(printf '1%.0s' {1..64})
widevine_libcrypto_sha256=$(printf '2%.0s' {1..64})
widevine_manifest_sha256=$(printf '3%.0s' {1..64})
EOF

log="${work}/adb.log"
state="${work}/home-role"
out="${work}/out"

cat > "${work}/bin/adb" <<'STUB'
#!/usr/bin/env bash
set -u
printf 'adb %s\n' "$*" >> "${STUB_LOG}"
if [[ "${1:-}" == "devices" ]]; then
  printf 'List of devices attached\nsugar1-stub\tdevice\n\n'
  exit 0
fi
if [[ "${1:-}" == "-s" ]]; then
  shift 2
fi
if [[ "${1:-}" == "install" ]]; then
  apk_path="${*: -1}"
  if [[ "${apk_path}" == *ghostgalleon.apk && "${STUB_GG_INCOMPAT:-0}" == "1" ]]; then
    printf 'Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match]\n' >&2
    exit 1
  fi
  printf 'Success\n'
  exit 0
fi
if [[ "${1:-}" == "shell" ]]; then
  shift
  cmd="$*"
  case "${cmd}" in
    "su -c id")
      printf 'uid=0(root) gid=0(root)\n'
      ;;
    "su -c 'magisk -V'")
      printf '31100\n'
      ;;
    "getprop ro.build.display.id")
      printf 'CP2A.260605.016 release-keys\n'
      ;;
    "getprop ro.boot.slot_suffix")
      printf '_b\n'
      ;;
    "getprop ro.product.manufacturer")
      printf 'ONEXSUGAR\n'
      ;;
    "getprop ro.product.model")
      printf 'SUGAR 1\n'
      ;;
    "settings get secure show_ime_with_hard_keyboard")
      printf '1\n'
      ;;
    "settings get secure navigation_mode")
      printf '0\n'
      ;;
    "dumpsys display")
      printf 'physicalPort=131 DisplayDeviceInfo{ state ON, committedState ON\n'
      printf 'physicalPort=132 DisplayDeviceInfo{ state ON, committedState ON\n'
      ;;
    *"pwmfan"*)
      printf '0 0\n'
      ;;
    *"cat > /data/adb/sugar-release-stage/"*)
      cat >/dev/null
      ;;
    *"magisk --install-module"*)
      printf 'Installing module\n'
      ;;
    *"rm -rf /data/adb/sugar-release-stage"*)
      ;;
    *"test -d /data/adb/modules/"*)
      exit 0
      ;;
    *"module.prop"*)
      printf 'version=v1.0\n'
      ;;
    *"service list | grep -Fq android.hardware.drm.IDrmFactory/widevine"*)
      exit 0
      ;;
    "pm path com.visorcraft.sugar1toolbox")
      printf 'package:/data/app/toolbox/base.apk\n'
      ;;
    "dumpsys package com.visorcraft.sugar1toolbox")
      printf '    versionName=v26.12.9\n'
      ;;
    "pm path com.visorcraft.ghostgalleon")
      printf 'package:/data/app/ghostgalleon/base.apk\n'
      ;;
    "dumpsys package com.visorcraft.ghostgalleon")
      printf '    versionName=0.17.1\n'
      ;;
    "su -c 'cmd role add-role-holder --user 0 android.app.role.HOME com.visorcraft.ghostgalleon'")
      if [[ "${STUB_ROLE_FAIL:-0}" == "1" ]]; then
        exit 1
      fi
      if [[ "${STUB_ROLE_NOSETTLE:-0}" != "1" ]]; then
        printf 'com.visorcraft.ghostgalleon\n' > "${STUB_STATE}"
      fi
      ;;
    "cmd role get-role-holders --user 0 android.app.role.HOME")
      if [[ -f "${STUB_STATE}" ]]; then
        cat "${STUB_STATE}"
      else
        printf 'com.android.launcher3\n'
      fi
      ;;
    *)
      printf 'unexpected stub shell: %s\n' "${cmd}" >&2
      exit 97
      ;;
  esac
  exit 0
fi
printf 'unexpected stub adb: %s\n' "$*" >&2
exit 96
STUB
chmod 755 "${work}/bin/adb"

assert_contains() { # label, file, fixed string
  local label="$1" file="$2" want="$3"
  if grep -Fq -- "${want}" "${file}"; then
    ok "${label}"
  else
    bad "${label}: missing '${want}'"
    sed 's/^/      /' "${file}" | tail -12
  fi
}

# 1. --dry-run mentions Ghost Galleon + default Home role, and --no-launcher skips it.
bash "${work}/repo/scripts/install-tweaks.sh" --dry-run > "${out}" 2>&1
assert_contains "dry-run plans Ghost Galleon install and default Home role" \
  "${out}" "set com.visorcraft.ghostgalleon as default Home launcher"

bash "${work}/repo/scripts/install-tweaks.sh" --dry-run --no-launcher > "${out}" 2>&1
assert_contains "dry-run --no-launcher skips Ghost Galleon" \
  "${out}" "skip Ghost Galleon launcher (--no-launcher)"
assert_contains "dry-run plans Widevine L3 by default" \
  "${out}" "Widevine L3 DRM module (sugar-widevine-l3)"

bash "${work}/repo/scripts/install-tweaks.sh" --dry-run --no-widevine > "${out}" 2>&1
assert_contains "dry-run --no-widevine skips Widevine L3" \
  "${out}" "skip Widevine L3 DRM (--no-widevine)"

# 2. Happy path: Toolbox installs BEFORE Ghost Galleon, then HOME role is set.
: > "${log}"
printf 'com.android.launcher3\n' > "${state}"
if env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
     bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu > "${out}" 2>&1; then
  ok "apply installs Toolbox and Ghost Galleon and sets default Home launcher"
else
  bad "apply happy path failed"
  sed 's/^/      /' "${out}" | tail -15
fi
tb_line="$(grep -n 'install -r .*toolbox.apk' "${log}" | head -n 1 | cut -d: -f1 || true)"
gg_line="$(grep -n 'install -r .*ghostgalleon.apk' "${log}" | head -n 1 | cut -d: -f1 || true)"
role_line="$(grep -n 'add-role-holder --user 0 android.app.role.HOME com.visorcraft.ghostgalleon' "${log}" | head -n 1 | cut -d: -f1 || true)"
if [[ -n "${tb_line}" && -n "${gg_line}" && -n "${role_line}" && "${tb_line}" -lt "${gg_line}" && "${gg_line}" -lt "${role_line}" ]]; then
  ok "install order is Toolbox -> Ghost Galleon -> HOME role"
else
  bad "unexpected install order (tb=${tb_line:-none}, gg=${gg_line:-none}, role=${role_line:-none})"
fi
assert_contains "apply reports default Home launcher set" \
  "${out}" "default Home launcher set to com.visorcraft.ghostgalleon"
assert_contains "apply installs Widevine L3 by default" \
  "${log}" "widevine --lock "

# 2b. --no-widevine skips Widevine L3 cleanly.
: > "${log}"
printf 'com.android.launcher3\n' > "${state}"
if env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
     bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu --no-widevine > "${out}" 2>&1; then
  ok "apply --no-widevine succeeds"
else
  bad "apply --no-widevine failed"
fi
if ! grep -Fq 'widevine --lock' "${log}"; then
  ok "--no-widevine does not invoke install-widevine-l3.sh"
else
  bad "--no-widevine still invoked install-widevine-l3.sh"
fi

# 3. --check reports Ghost Galleon version and active HOME role holder.
if env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
     bash "${work}/repo/scripts/install-tweaks.sh" --check > "${out}" 2>&1; then
  ok "check exits 0"
else
  bad "check failed"
fi
assert_contains "check reports Ghost Galleon installed" \
  "${out}" "launcher com.visorcraft.ghostgalleon installed (versionName 0.17.1)"
assert_contains "check reports Ghost Galleon as active Home role" \
  "${out}" "home     com.visorcraft.ghostgalleon"
assert_contains "check reports Widevine L3 module present" \
  "${out}" "module   sugar-widevine-l3 present"
assert_contains "check reports Widevine L3 registered" \
  "${out}" "widevine L3 registered (android.hardware.drm.IDrmFactory/widevine)"

# 4. --no-launcher skips Ghost Galleon install and role change.
: > "${log}"
printf 'com.android.launcher3\n' > "${state}"
if env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
     bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu --no-launcher > "${out}" 2>&1; then
  ok "apply --no-launcher succeeds"
else
  bad "apply --no-launcher failed"
fi
if ! grep -Fq 'ghostgalleon.apk' "${log}" && ! grep -Fq 'add-role-holder' "${log}"; then
  ok "--no-launcher sends neither Ghost Galleon install nor HOME role change"
else
  bad "--no-launcher still touched Ghost Galleon or HOME role"
fi

# 5. Tampered Ghost Galleon APK is refused before install or role change.
: > "${log}"
cp "${work}/repo/release/ghostgalleon.apk" "${work}/ghostgalleon.good"
printf 'tampered' >> "${work}/repo/release/ghostgalleon.apk"
rc=0
env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
  bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu > "${out}" 2>&1 || rc=$?
mv "${work}/ghostgalleon.good" "${work}/repo/release/ghostgalleon.apk"
if [[ "${rc}" -ne 0 ]] && ! grep -Fq 'ghostgalleon.apk' "${log}" && ! grep -Fq 'add-role-holder' "${log}"; then
  ok "tampered Ghost Galleon APK is refused before adb install or role change"
else
  bad "tampered Ghost Galleon APK was not cleanly refused (rc=${rc})"
fi

# 6. Signature mismatch stops without uninstalling or changing HOME role.
: > "${log}"
rc=0
env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" STUB_GG_INCOMPAT=1 \
  bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]] && ! grep -Fq 'uninstall' "${log}" && ! grep -Fq 'add-role-holder' "${log}"; then
  ok "INSTALL_FAILED_UPDATE_INCOMPATIBLE stops without uninstalling or setting HOME role"
else
  bad "signature mismatch handling failed (rc=${rc})"
fi
assert_contains "signature mismatch explains manual uninstall" \
  "${out}" "adb uninstall com.visorcraft.ghostgalleon"

# 7. HOME role failing to settle is refused loudly.
: > "${log}"
printf 'com.android.launcher3\n' > "${state}"
rc=0
env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" STUB_ROLE_NOSETTLE=1 \
  bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]]; then
  ok "unsettled HOME role is refused loudly"
else
  bad "unsettled HOME role should have failed"
fi
assert_contains "unsettled HOME role error names actual holder" \
  "${out}" "did not settle on com.visorcraft.ghostgalleon"

# 8. APK Signature Scheme v2 certificate pin is checked cleanly even without apksigner/keytool.
v2_apk="${work}/repo/release/ghostgalleon-v2.apk"
v2_cert_sha="$(python3 - "${v2_apk}" <<'PY'
import hashlib, struct, sys

def lp(b): return struct.pack("<I", len(b)) + b

cert = b"synthetic-der-cert-for-ghost-galleon-v2-test"
signed_data = lp(b"") + lp(lp(cert))
signer = lp(signed_data)
signers = lp(signer)
v2_payload = lp(signers)
pair = struct.pack("<QI", 4 + len(v2_payload), 0x7109871A) + v2_payload
block_size = len(pair) + 24
sig_block = struct.pack("<Q", block_size) + pair + struct.pack("<Q", block_size) + b"APK Sig Block 42"
# Minimal zip prefix + APK Sig Block + EOCD pointing to cd_offset = len(sig_block).
eocd = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, 0, 0, 0, len(sig_block), 0)
with open(sys.argv[1], "wb") as f:
    f.write(sig_block + eocd)
print(hashlib.sha256(cert).hexdigest())
PY
)"
cat >> "${work}/repo/release/release.lock" <<EOF
launcher_apk_zip=ghostgalleon-v2.apk
launcher_apk_sha256=$(sha "${v2_apk}")
launcher_apk_cert_sha256=${v2_cert_sha}
EOF
: > "${log}"
printf 'com.android.launcher3\n' > "${state}"
if env ANDROID_HOME=/nonexistent ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
     bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu > "${out}" 2>&1; then
  ok "v2-only APK certificate pin passes without apksigner"
else
  bad "v2-only APK certificate pin failed"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "v2-only APK reports verified signing certificate" \
  "${out}" "verified ghostgalleon-v2.apk signing certificate ${v2_cert_sha}"

sed -i "s/^launcher_apk_cert_sha256=.*/launcher_apk_cert_sha256=$(printf '0%.0s' {1..64})/" "${work}/repo/release/release.lock"
: > "${log}"
rc=0
env ANDROID_HOME=/nonexistent ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STATE="${state}" \
  bash "${work}/repo/scripts/install-tweaks.sh" --skip-fixes --no-gpu > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]] && ! grep -Fq 'ghostgalleon-v2.apk' "${log}" && ! grep -Fq 'add-role-holder' "${log}"; then
  ok "v2-only APK certificate mismatch is refused before adb install"
else
  bad "v2-only APK certificate mismatch was not refused cleanly (rc=${rc})"
fi

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
