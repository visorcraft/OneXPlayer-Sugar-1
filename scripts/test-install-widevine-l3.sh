#!/usr/bin/env bash
# Exercise install-widevine-l3.sh against synthetic APEX inputs and a stub adb.
# Never uses the network or contacts a real device.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

pass=0
fail=0
ok()  { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

sha() { sha256sum "$1" | cut -d' ' -f1; }

mkdir -p "${work}/repo/scripts" "${work}/repo/release" "${work}/bin" "${work}/publish"
cp "${here}/install-widevine-l3.sh" "${work}/repo/scripts/"
cp -R "${here}/widevine-l3" "${work}/repo/scripts/"

# Build a real minimal ext4 filesystem image inside a synthetic .apex zip using
# pure Python so the test exercises the exact ext4 extent-tree extractor offline.
python3 - "${work}/publish" <<'PY'
import hashlib
import pathlib
import struct
import sys
import zipfile

out = pathlib.Path(sys.argv[1])
bs = 1024
total_blocks = 64
img = bytearray(bs * total_blocks)

# Superblock at offset 1024 (block 1)
sb_off = 1024
struct.pack_into("<I", img, sb_off + 0x00, 16)       # s_inodes_count
struct.pack_into("<I", img, sb_off + 0x04, total_blocks)  # s_blocks_count_lo
struct.pack_into("<I", img, sb_off + 0x14, 1)        # s_first_data_block (1 for 1024B blocks)
struct.pack_into("<I", img, sb_off + 0x18, 0)        # s_log_block_size (1024 << 0)
struct.pack_into("<I", img, sb_off + 0x20, total_blocks)  # s_blocks_per_group
struct.pack_into("<I", img, sb_off + 0x28, 16)       # s_inodes_per_group
struct.pack_into("<H", img, sb_off + 0x38, 0xEF53)   # s_magic
struct.pack_into("<I", img, sb_off + 0x4C, 1)        # s_rev_level = dynamic
struct.pack_into("<H", img, sb_off + 0x58, 128)      # s_inode_size
struct.pack_into("<I", img, sb_off + 0x60, 0x40)     # INCOMPAT_EXTENTS

# Block group descriptor table at block 2 (offset 2048); inode table at block 4
struct.pack_into("<I", img, 2 * bs + 8, 4)

def write_inode(ino: int, mode: int, data: bytes, start_blk: int):
    off = 4 * bs + (ino - 1) * 128
    struct.pack_into("<H", img, off + 0x00, mode)
    struct.pack_into("<I", img, off + 0x04, len(data))
    struct.pack_into("<I", img, off + 0x20, 0x80000)  # EXT4_EXTENTS_FL
    nblks = max(1, (len(data) + bs - 1) // bs)
    # Extent header: magic=0xF30A, entries=1, max=4, depth=0
    struct.pack_into("<HHHH", img, off + 0x28, 0xF30A, 1, 4, 0)
    # Extent leaf: ee_block=0, ee_len=nblks, ee_start_hi=0, ee_start_lo=start_blk
    struct.pack_into("<IHHI", img, off + 0x28 + 12, 0, nblks, 0, start_blk)
    img[start_blk * bs : start_blk * bs + len(data)] = data

def make_dir(entries):
    buf = bytearray()
    for i, (ino, name, ftype) in enumerate(entries):
        nb = name.encode("utf-8")
        raw_len = (8 + len(nb) + 3) & ~3
        rec_len = (bs - len(buf)) if i == len(entries) - 1 else raw_len
        buf.extend(struct.pack("<IHBB", ino, rec_len, len(nb), ftype))
        buf.extend(nb)
        buf.extend(b"\x00" * (rec_len - 8 - len(nb)))
    return bytes(buf)

manifest_bytes = b"synthetic-apex-manifest-v18\n"
hal_bytes = b"\x7fELFsynthetic-widevine-hal-binary" * 90  # spans >2 blocks
crypto_bytes = b"\x7fELFsynthetic-widevine-libcrypto" * 60

# Inodes: 2=/, 3=bin, 4=bin/hw, 5=lib64, 6=apex_manifest.pb, 7=hal, 8=libcrypto.so
write_inode(2, 0x41ED, make_dir([(2, ".", 2), (2, "..", 2), (6, "apex_manifest.pb", 1), (3, "bin", 2), (5, "lib64", 2)]), 10)
write_inode(3, 0x41ED, make_dir([(3, ".", 2), (2, "..", 2), (4, "hw", 2)]), 11)
write_inode(4, 0x41ED, make_dir([(4, ".", 2), (3, "..", 2), (7, "android.hardware.drm-service.widevine", 1)]), 12)
write_inode(5, 0x41ED, make_dir([(5, ".", 2), (2, "..", 2), (8, "libcrypto.so", 1)]), 13)
write_inode(6, 0x81A4, manifest_bytes, 14)
write_inode(7, 0x81ED, hal_bytes, 16)
write_inode(8, 0x81A4, crypto_bytes, 24)

apex_path = out / "com.google.android.widevine.nonupdatable.apex"
with zipfile.ZipFile(apex_path, "w", compression=zipfile.ZIP_STORED) as zf:
    zf.writestr("apex_payload.img", bytes(img))

(out / "digests.env").write_text(
    f"manifest_sha={hashlib.sha256(manifest_bytes).hexdigest()}\n"
    f"hal_sha={hashlib.sha256(hal_bytes).hexdigest()}\n"
    f"crypto_sha={hashlib.sha256(crypto_bytes).hexdigest()}\n"
)
PY

manifest_sha=""
hal_sha=""
crypto_sha=""
# shellcheck source=/dev/null
source "${work}/publish/digests.env"
apex_pub="${work}/publish/com.google.android.widevine.nonupdatable.apex"

cat > "${work}/repo/release/release.lock" <<EOF
widevine_apex_name=com.google.android.widevine.nonupdatable.apex
widevine_apex_url=file://${apex_pub}
widevine_apex_sha256=$(sha "${apex_pub}")
widevine_apex_bytes=$(stat -c %s "${apex_pub}")
widevine_hal_sha256=${hal_sha}
widevine_libcrypto_sha256=${crypto_sha}
widevine_manifest_sha256=${manifest_sha}
EOF

log="${work}/adb.log"
stage_dir="${work}/device-stage"
mod_dir="${work}/device-module"
out="${work}/out"

cat > "${work}/bin/adb" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'adb %s\n' "$*" >> "${STUB_LOG}"
if [[ "${1:-}" == "devices" ]]; then
  printf 'List of devices attached\nsugar1-stub\tdevice\n\n'
  exit 0
fi
if [[ "${1:-}" == "-s" ]]; then
  shift 2
fi
if [[ "${1:-}" == "shell" ]]; then
  shift
  cmd="$*"
  case "${cmd}" in
    "su -c id")
      printf 'uid=0(root) gid=0(root)\n'
      ;;
    *"mkdir -p /data/adb/sugar-widevine-stage && chmod 700 /data/adb/sugar-widevine-stage"*)
      rm -rf "${STUB_STAGE}"
      mkdir -p "${STUB_STAGE}"
      ;;
    *"cat > /data/adb/sugar-widevine-stage/sugar-widevine-l3.zip"*)
      cat > "${STUB_STAGE}/sugar-widevine-l3.zip"
      ;;
    *"sha256sum /data/adb/sugar-widevine-stage/sugar-widevine-l3.zip"*)
      if [[ "${STUB_BAD_STAGE_SHA:-0}" == "1" ]]; then
        printf '0000000000000000000000000000000000000000000000000000000000000000  /data/adb/sugar-widevine-stage/sugar-widevine-l3.zip\n'
      else
        sha256sum "${STUB_STAGE}/sugar-widevine-l3.zip"
      fi
      ;;
    *"magisk --install-module /data/adb/sugar-widevine-stage/sugar-widevine-l3.zip"*)
      mkdir -p "${STUB_MOD}"
      unzip -qo "${STUB_STAGE}/sugar-widevine-l3.zip" -d "${STUB_MOD}"
      printf -- '- Done\n'
      ;;
    *"rm -rf /data/adb/sugar-widevine-stage"*)
      rm -rf "${STUB_STAGE}"
      ;;
    *"rm -rf /data/adb/modules/sugar-widevine-l3"*)
      rm -rf "${STUB_MOD}" "${STUB_STAGE}"
      ;;
    *"test -d /data/adb/modules/sugar-widevine-l3"*)
      [[ -d "${STUB_MOD}" ]]
      ;;
    *"module.prop"*)
      cat "${STUB_MOD}/module.prop"
      ;;
    *"grep -Fq /apex/com.google.android.widevine /proc/1/mountinfo"*)
      [[ -d "${STUB_MOD}" ]]
      ;;
    *"service list | grep -Fq android.hardware.drm.IDrmFactory/widevine"*)
      [[ -d "${STUB_MOD}" ]]
      ;;
    *"pidof android.hardware.drm-service.widevine"*)
      [[ -d "${STUB_MOD}" ]]
      ;;
    *"test -d /data/vendor/mediadrm"*)
      exit 0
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

assert_contains() {
  local label="$1" file="$2" want="$3"
  if grep -Fq -- "${want}" "${file}"; then
    ok "${label}"
  else
    bad "${label}: missing '${want}'"
    sed 's/^/      /' "${file}" | tail -12
  fi
}

# 1. --dry-run touches nothing and explains the plan.
bash "${work}/repo/scripts/install-widevine-l3.sh" --dry-run > "${out}" 2>&1
assert_contains "dry-run plans verified extraction and root staging" \
  "${out}" "extract and SHA-256 verify apex_manifest.pb"

# 2. --build-zip downloads from file:// URL, extracts ext4 payload, verifies every digest.
built="${work}/built.zip"
bash "${work}/repo/scripts/install-widevine-l3.sh" --cache-dir "${work}/cache" --build-zip "${built}" > "${out}" 2>&1
built_list="$(unzip -l "${built}")"
if [[ -f "${built}" ]] && grep -Fq "apex/bin/hw/android.hardware.drm-service.widevine" <<< "${built_list}" && \
   grep -Fq "system/vendor/etc/vintf/manifest/android.hardware.drm-service.widevine.xml" <<< "${built_list}"; then
  ok "--build-zip extracts synthetic ext4 APEX and packs module zip"
else
  bad "--build-zip failed to build expected module zip"
  sed 's/^/      /' "${out}" | tail -12
fi

# 3. Tampered APEX is refused before extraction or device access.
cp "${apex_pub}" "${work}/bad.apex"
printf 'x' >> "${work}/bad.apex"
rc=0
bash "${work}/repo/scripts/install-widevine-l3.sh" --apex "${work}/bad.apex" --build-zip "${work}/bad.zip" > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 && ! -f "${work}/bad.zip" ]]; then
  ok "tampered APEX is refused before building zip"
else
  bad "tampered APEX was not refused (rc=${rc})"
fi

# 4. Inner extracted digest mismatch is refused even when outer APEX matches.
cp "${work}/repo/release/release.lock" "${work}/bad-inner.lock"
sed -i 's/^widevine_hal_sha256=.*/widevine_hal_sha256=0000000000000000000000000000000000000000000000000000000000000000/' "${work}/bad-inner.lock"
rc=0
bash "${work}/repo/scripts/install-widevine-l3.sh" --lock "${work}/bad-inner.lock" --apex "${apex_pub}" --build-zip "${work}/bad2.zip" > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 && ! -f "${work}/bad2.zip" ]]; then
  ok "inner HAL SHA-256 mismatch is refused"
else
  bad "inner HAL SHA-256 mismatch was not refused (rc=${rc})"
fi

# 5. Staged SHA-256 mismatch on device aborts before magisk --install-module.
: > "${log}"
rm -rf "${mod_dir}"
rc=0
env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STAGE="${stage_dir}" STUB_MOD="${mod_dir}" STUB_BAD_STAGE_SHA=1 \
  bash "${work}/repo/scripts/install-widevine-l3.sh" --cache-dir "${work}/cache" > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]] && ! grep -Fq 'magisk --install-module' "${log}" && [[ ! -d "${mod_dir}" ]]; then
  ok "staged digest mismatch stops before magisk --install-module"
else
  bad "staged digest mismatch did not stop cleanly (rc=${rc})"
fi

# 6. Full install stages via root 0700 dir, verifies digest, installs module, cleans stage.
: > "${log}"
rm -rf "${mod_dir}"
if env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STAGE="${stage_dir}" STUB_MOD="${mod_dir}" \
     bash "${work}/repo/scripts/install-widevine-l3.sh" --cache-dir "${work}/cache" > "${out}" 2>&1; then
  ok "install stages, verifies, and installs sugar-widevine-l3"
else
  bad "install happy path failed"
  sed 's/^/      /' "${out}" | tail -12
fi
if grep -Fq 'chmod 700 /data/adb/sugar-widevine-stage' "${log}" && \
   grep -Fq 'magisk --install-module /data/adb/sugar-widevine-stage/sugar-widevine-l3.zip' "${log}" && \
   [[ -f "${mod_dir}/apex/bin/hw/android.hardware.drm-service.widevine" ]] && \
   [[ ! -d "${stage_dir}" ]]; then
  ok "install uses 0700 root staging, unpacks HAL, and cleans up stage"
else
  bad "install staging or cleanup invariant failed"
fi

# 7. --check reports healthy state after install.
if env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STAGE="${stage_dir}" STUB_MOD="${mod_dir}" \
     bash "${work}/repo/scripts/install-widevine-l3.sh" --check > "${out}" 2>&1; then
  ok "--check exits 0 when module, mount, service, and daemon are active"
else
  bad "--check failed on healthy state"
  sed 's/^/      /' "${out}" | tail -12
fi
assert_contains "--check reports Widevine service registered" "${out}" "IDrmFactory/widevine registered"

# 8. --remove removes module and --check then exits non-zero.
env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STAGE="${stage_dir}" STUB_MOD="${mod_dir}" \
  bash "${work}/repo/scripts/install-widevine-l3.sh" --remove > "${out}" 2>&1
rc=0
env ADB="${work}/bin/adb" STUB_LOG="${log}" STUB_STAGE="${stage_dir}" STUB_MOD="${mod_dir}" \
  bash "${work}/repo/scripts/install-widevine-l3.sh" --check > "${out}" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 && ! -d "${mod_dir}" ]]; then
  ok "--remove uninstalls module and --check reports absent"
else
  bad "--remove or post-remove --check failed (rc=${rc})"
fi

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
