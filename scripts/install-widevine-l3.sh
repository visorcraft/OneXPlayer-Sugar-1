#!/usr/bin/env bash
# Install systemless Widevine L3 software DRM on the OneXPlayer Sugar 1.
#
# Stock Sugar 1 ships without a Widevine HAL, and Qualcomm TrustZone rejects
# hardware L1 because the factory never licensed Widevine/CPZ or provisioned an
# L1 keybox. This script downloads the pinned upstream Widevine APEX (never
# redistributed in this repository), verifies its exact size and SHA-256 plus
# the SHA-256 of each extracted payload file, builds the reversible Magisk module
# sugar-widevine-l3, and installs it via a root-owned 0700 staging directory.
#
# Usage:
#   scripts/install-widevine-l3.sh                  download, build, and install
#   scripts/install-widevine-l3.sh --check          report live Widevine L3 state
#   scripts/install-widevine-l3.sh --dry-run        print the plan, change nothing
#   scripts/install-widevine-l3.sh --build-zip ZIP  build the verified module zip only
#   scripts/install-widevine-l3.sh --remove         remove the Magisk module
#
# Options:
#   --apex FILE        use a local pinned Widevine APEX instead of downloading
#   --cache-dir DIR    cache directory for the downloaded APEX
#   --lock FILE        alternate release.lock file
#   -h, --help         show this help

# shellcheck disable=SC2154  # pinned values come from release/release.lock
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"
src="${here}/widevine-l3"
mod=sugar-widevine-l3
cache_dir="${repo}/release/downloads"
apex_file=""
build_zip=""
mode=install
tmp_work=""
trap '[[ -z "${tmp_work}" ]] || rm -rf "${tmp_work}"' EXIT

die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) mode=check; shift ;;
    --dry-run) mode=dry; shift ;;
    --remove) mode=remove; shift ;;
    --build-zip)
      [[ $# -ge 2 ]] || die "--build-zip needs a path"
      mode=build
      build_zip="$2"
      shift 2
      ;;
    --apex)
      [[ $# -ge 2 ]] || die "--apex needs a file"
      apex_file="$2"
      shift 2
      ;;
    --cache-dir)
      [[ $# -ge 2 ]] || die "--cache-dir needs a directory"
      cache_dir="$2"
      shift 2
      ;;
    --lock)
      [[ $# -ge 2 ]] || die "--lock needs a file"
      lock="$2"
      shift 2
      ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -f "${lock}" ]] || die "missing ${lock}"
# shellcheck source=../release/release.lock
source "${lock}"

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi

serial=""
as_root() { "${ADB}" -s "${serial}" shell "su -c '$*'" 2>/dev/null | tr -d '\r'; }

require_adb_root() {
  local -a list=()
  local id
  [[ -n "${ADB}" ]] || die "adb not found. Set ADB= or install platform-tools."
  mapfile -t list < <("${ADB}" devices | awk 'NR>1 && $2=="device" {print $1}')
  [[ "${#list[@]}" -eq 1 ]] || die "expected exactly one adb device, found ${#list[@]}"
  serial="${list[0]}"
  id="$("${ADB}" -s "${serial}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
  [[ "${id}" == *"uid=0(root)"* ]] || \
    die "the shell is not root. Grant com.android.shell in Magisk Superuser, then run this again."
}

require_pins() {
  local key
  for key in widevine_apex_name widevine_apex_url widevine_apex_sha256 widevine_apex_bytes \
             widevine_hal_sha256 widevine_libcrypto_sha256 widevine_manifest_sha256; do
    [[ -n "${!key:-}" ]] || die "${lock} does not pin ${key}"
  done
  for f in module.prop customize.sh post-fs-data.sh service.sh sepolicy.rule \
           android.hardware.drm-service.widevine.xml; do
    [[ -f "${src}/${f}" ]] || die "missing module template ${src}/${f}"
  done
}

verify_apex_file() { # file
  local f="$1" got_bytes got_sha
  [[ -f "${f}" ]] || die "Widevine APEX not found: ${f}"
  got_bytes="$(stat -c %s "${f}")"
  [[ "${got_bytes}" == "${widevine_apex_bytes}" ]] || \
    die "${f}: size ${got_bytes} bytes, release.lock pins ${widevine_apex_bytes}"
  got_sha="$(sha256sum "${f}" | cut -d' ' -f1)"
  [[ "${got_sha}" == "${widevine_apex_sha256}" ]] || \
    die "${f}: sha256 ${got_sha}, release.lock pins ${widevine_apex_sha256}"
  say "verified $(basename "${f}")"
}

ensure_apex() {
  local url="${WIDEVINE_APEX_URL:-${widevine_apex_url}}"
  local dest part got_bytes got_sha
  local -a curl_opts=(-fL --retry 3 --retry-delay 2)

  if [[ -n "${apex_file}" ]]; then
    verify_apex_file "${apex_file}"
    return 0
  fi

  dest="${cache_dir}/${widevine_apex_name}"
  if [[ -f "${dest}" ]]; then
    got_bytes="$(stat -c %s "${dest}")"
    got_sha="$(sha256sum "${dest}" | cut -d' ' -f1)"
    if [[ "${got_bytes}" == "${widevine_apex_bytes}" && "${got_sha}" == "${widevine_apex_sha256}" ]]; then
      say "cached   ${widevine_apex_name} (${dest})"
      apex_file="${dest}"
      return 0
    fi
    say "cached ${widevine_apex_name} did not match release.lock; re-downloading"
  fi

  command -v curl >/dev/null 2>&1 || die "curl is required to download ${widevine_apex_name}; install curl or pass --apex FILE"
  mkdir -p "${cache_dir}"
  part="${dest}.part.$$"
  rm -f "${part}"
  if [[ -t 1 ]]; then
    curl_opts+=(--progress-bar)
  else
    curl_opts+=(-sS)
  fi
  say "downloading ${widevine_apex_name}..."
  if ! curl "${curl_opts[@]}" -o "${part}" "${url}"; then
    rm -f "${part}"
    die "failed to download ${widevine_apex_name} from ${url}"
  fi
  got_bytes="$(stat -c %s "${part}")"
  if [[ "${got_bytes}" != "${widevine_apex_bytes}" ]]; then
    rm -f "${part}"
    die "${widevine_apex_name}: downloaded ${got_bytes} bytes, release.lock pins ${widevine_apex_bytes}"
  fi
  got_sha="$(sha256sum "${part}" | cut -d' ' -f1)"
  if [[ "${got_sha}" != "${widevine_apex_sha256}" ]]; then
    rm -f "${part}"
    die "${widevine_apex_name}: downloaded sha256 ${got_sha}, release.lock pins ${widevine_apex_sha256}"
  fi
  mv -f "${part}" "${dest}"
  say "verified ${widevine_apex_name} (${dest})"
  apex_file="${dest}"
}

build_module_zip() { # apex_path, out_zip
  local apex="$1" out="$2"
  command -v python3 >/dev/null 2>&1 || die "python3 is required to extract the Widevine APEX payload"
  mkdir -p "$(dirname "${out}")"
  python3 - "${apex}" "${src}" "${out}" \
    "${widevine_manifest_sha256}" "${widevine_hal_sha256}" "${widevine_libcrypto_sha256}" <<'PY'
import hashlib
import pathlib
import struct
import sys
import zipfile


class Ext4Image:
    """Minimal read-only ext2/ext4 reader for extracting files from apex_payload.img."""

    def __init__(self, data: bytes):
        self.data = data
        if len(data) < 2048:
            raise ValueError("ext4 image too small")
        sb = data[1024:2048]
        magic = struct.unpack_from("<H", sb, 0x38)[0]
        if magic != 0xEF53:
            raise ValueError(f"bad ext4 superblock magic: 0x{magic:04x}")
        self.first_data_block = struct.unpack_from("<I", sb, 0x14)[0]
        log_block_size = struct.unpack_from("<I", sb, 0x18)[0]
        self.block_size = 1024 << log_block_size
        self.inodes_per_group = struct.unpack_from("<I", sb, 0x28)[0]
        rev_level = struct.unpack_from("<I", sb, 0x4C)[0]
        self.inode_size = struct.unpack_from("<H", sb, 0x58)[0] if rev_level >= 1 else 128
        incompat = struct.unpack_from("<I", sb, 0x60)[0]
        desc_size = struct.unpack_from("<H", sb, 0xFE)[0] if (incompat & 0x80) else 32
        self.desc_size = desc_size if desc_size >= 64 else 32
        self.bgdt_offset = (self.first_data_block + 1) * self.block_size

    def _read_block(self, blk: int) -> bytes:
        if blk == 0:
            return b"\x00" * self.block_size
        off = blk * self.block_size
        end = off + self.block_size
        if end > len(self.data):
            raise ValueError(f"block {blk} out of bounds")
        return self.data[off:end]

    def _inode_bytes(self, ino: int) -> bytes:
        if ino < 1:
            raise ValueError(f"invalid inode {ino}")
        grp = (ino - 1) // self.inodes_per_group
        idx = (ino - 1) % self.inodes_per_group
        gd_off = self.bgdt_offset + grp * self.desc_size
        tbl_lo = struct.unpack_from("<I", self.data, gd_off + 8)[0]
        tbl_hi = struct.unpack_from("<I", self.data, gd_off + 0x28)[0] if self.desc_size >= 64 else 0
        tbl_blk = tbl_lo | (tbl_hi << 32)
        off = tbl_blk * self.block_size + idx * self.inode_size
        return self.data[off : off + self.inode_size]

    def _collect_extents(self, node: bytes, out: list):
        eh_magic, eh_entries, _eh_max, eh_depth = struct.unpack_from("<HHHH", node, 0)
        if eh_magic != 0xF30A:
            raise ValueError(f"bad ext4 extent magic: 0x{eh_magic:04x}")
        for i in range(eh_entries):
            pos = 12 + i * 12
            if eh_depth == 0:
                ee_block, ee_len, ee_start_hi, ee_start_lo = struct.unpack_from("<IHHI", node, pos)
                uninit = ee_len > 32768
                count = (ee_len - 32768) if uninit else ee_len
                phys = ee_start_lo | (ee_start_hi << 32)
                out.append((ee_block, count, 0 if uninit else phys))
            else:
                _ei_block, ei_leaf_lo, ei_leaf_hi = struct.unpack_from("<IIH", node, pos)
                leaf_blk = ei_leaf_lo | (ei_leaf_hi << 32)
                self._collect_extents(self._read_block(leaf_blk), out)

    def _read_indirect(self, blk: int, level: int, blocks: list, limit: int):
        if len(blocks) >= limit:
            return
        if blk == 0:
            per = (self.block_size // 4) ** level
            blocks.extend([0] * min(per, limit - len(blocks)))
            return
        raw = self._read_block(blk)
        for (ptr,) in struct.iter_unpack("<I", raw):
            if len(blocks) >= limit:
                break
            if level == 1:
                blocks.append(ptr)
            else:
                self._read_indirect(ptr, level - 1, blocks, limit)

    def read_inode(self, ino: int) -> bytes:
        raw = self._inode_bytes(ino)
        mode = struct.unpack_from("<H", raw, 0x00)[0]
        size_lo = struct.unpack_from("<I", raw, 0x04)[0]
        flags = struct.unpack_from("<I", raw, 0x20)[0]
        i_block = raw[0x28 : 0x28 + 60]
        size_hi = struct.unpack_from("<I", raw, 0x6C)[0] if (mode & 0xF000) == 0x8000 else 0
        size = size_lo | (size_hi << 32)
        total_blocks = (size + self.block_size - 1) // self.block_size

        out = bytearray()
        if flags & 0x80000:
            extents = []
            self._collect_extents(i_block, extents)
            extents.sort(key=lambda e: e[0])
            cur = 0
            for logical, count, phys in extents:
                if logical > cur:
                    out.extend(b"\x00" * ((logical - cur) * self.block_size))
                    cur = logical
                for j in range(count):
                    out.extend(self._read_block(0 if phys == 0 else phys + j))
                cur = logical + count
            if cur < total_blocks:
                out.extend(b"\x00" * ((total_blocks - cur) * self.block_size))
        else:
            ptrs = list(struct.unpack_from("<15I", i_block, 0))
            blocks = ptrs[:12][:total_blocks]
            if len(blocks) < total_blocks:
                self._read_indirect(ptrs[12], 1, blocks, total_blocks)
            if len(blocks) < total_blocks:
                self._read_indirect(ptrs[13], 2, blocks, total_blocks)
            if len(blocks) < total_blocks:
                self._read_indirect(ptrs[14], 3, blocks, total_blocks)
            for b in blocks:
                out.extend(self._read_block(b))

        return bytes(out[:size])

    def lookup(self, path: str) -> bytes:
        ino = 2
        for part in [p for p in path.split("/") if p]:
            dir_bytes = self.read_inode(ino)
            pos = 0
            found = None
            while pos + 8 <= len(dir_bytes):
                entry_ino, rec_len, name_len, _ftype = struct.unpack_from("<IHBB", dir_bytes, pos)
                if rec_len < 8:
                    break
                if entry_ino != 0 and name_len > 0:
                    name = dir_bytes[pos + 8 : pos + 8 + name_len].decode("utf-8", errors="replace")
                    if name == part:
                        found = entry_ino
                        break
                pos += rec_len
            if found is None:
                raise FileNotFoundError(f"path not found in apex_payload.img: {path}")
            ino = found
        return self.read_inode(ino)


def add_zip_bytes(zf: zipfile.ZipFile, arcname: str, payload: bytes, mode: int):
    zi = zipfile.ZipInfo(arcname, date_time=(2026, 1, 1, 0, 0, 0))
    zi.compress_type = zipfile.ZIP_DEFLATED
    zi.create_system = 3  # Unix
    zi.external_attr = (0o100000 | mode) << 16
    zf.writestr(zi, payload)


apex_path, tmpl_dir, out_zip, want_manifest, want_hal, want_crypto = sys.argv[1:7]
with zipfile.ZipFile(apex_path, "r") as az:
    payload_img = az.read("apex_payload.img")

fs = Ext4Image(payload_img)
extracted = {
    "apex/apex_manifest.pb": (
        fs.lookup("apex_manifest.pb"),
        want_manifest,
        0o644,
    ),
    "apex/bin/hw/android.hardware.drm-service.widevine": (
        fs.lookup("bin/hw/android.hardware.drm-service.widevine"),
        want_hal,
        0o755,
    ),
    "apex/lib64/libcrypto.so": (
        fs.lookup("lib64/libcrypto.so"),
        want_crypto,
        0o644,
    ),
}

for arcname, (blob, want_sha, _mode) in extracted.items():
    got_sha = hashlib.sha256(blob).hexdigest()
    if got_sha != want_sha.lower():
        raise SystemExit(
            f"STOPPED: extracted {arcname} sha256 {got_sha}, release.lock pins {want_sha}"
        )

tdir = pathlib.Path(tmpl_dir)
templates = [
    ("module.prop", "module.prop", 0o644),
    ("customize.sh", "customize.sh", 0o644),
    ("post-fs-data.sh", "post-fs-data.sh", 0o755),
    ("service.sh", "service.sh", 0o755),
    ("sepolicy.rule", "sepolicy.rule", 0o644),
    (
        "android.hardware.drm-service.widevine.xml",
        "system/vendor/etc/vintf/manifest/android.hardware.drm-service.widevine.xml",
        0o644,
    ),
]

with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for src_name, arcname, mode in templates:
        add_zip_bytes(zf, arcname, (tdir / src_name).read_bytes(), mode)
    for arcname, (blob, _want, mode) in extracted.items():
        add_zip_bytes(zf, arcname, blob, mode)

print(f"built    {out_zip} ({pathlib.Path(out_zip).stat().st_size} bytes)")
PY
}

do_check() {
  require_adb_root
  local mod_present=0 version="" mounted=0 svc=0 running=0 datadir=0 prop
  if as_root "test -d /data/adb/modules/${mod} || test -d /data/adb/modules_update/${mod}" >/dev/null 2>&1; then
    mod_present=1
    prop="$(as_root "if [ -f /data/adb/modules_update/${mod}/module.prop ]; then cat /data/adb/modules_update/${mod}/module.prop; elif [ -f /data/adb/modules/${mod}/module.prop ]; then cat /data/adb/modules/${mod}/module.prop; fi" || true)"
    version="$(sed -n 's/^version=//p' <<< "${prop}" | head -n 1)"
  fi
  if as_root "grep -Fq /apex/com.google.android.widevine /proc/1/mountinfo" >/dev/null 2>&1; then
    mounted=1
  fi
  if as_root "service list | grep -Fq android.hardware.drm.IDrmFactory/widevine" >/dev/null 2>&1; then
    svc=1
  fi
  if as_root "pidof android.hardware.drm-service.widevine >/dev/null 2>&1" >/dev/null 2>&1; then
    running=1
  fi
  if as_root "test -d /data/vendor/mediadrm" >/dev/null 2>&1; then
    datadir=1
  fi

  if [[ "${mod_present}" -eq 1 ]]; then
    say "module   ${mod} present${version:+ (version ${version})}"
  else
    say "module   ${mod} absent"
  fi
  say "apex     /apex/com.google.android.widevine $([[ "${mounted}" -eq 1 ]] && echo mounted || echo 'NOT mounted')"
  say "service  IDrmFactory/widevine $([[ "${svc}" -eq 1 ]] && echo registered || echo 'NOT registered')"
  say "daemon   android.hardware.drm-service.widevine $([[ "${running}" -eq 1 ]] && echo running || echo 'NOT running')"
  say "storage  /data/vendor/mediadrm $([[ "${datadir}" -eq 1 ]] && echo present || echo missing)"

  [[ "${mod_present}" -eq 1 && "${mounted}" -eq 1 && "${svc}" -eq 1 && "${running}" -eq 1 ]]
}

do_remove() {
  require_adb_root
  as_root "rm -rf /data/adb/modules/${mod} /data/adb/modules_update/${mod} /data/adb/sugar-widevine-stage /data/adb/sugar-widevine-l3.log" >/dev/null
  say "Removed ${mod}. Reboot to unload Widevine L3 cleanly."
}

do_install() {
  require_pins
  require_adb_root
  ensure_apex

  local zip_path want got stage="/data/adb/sugar-widevine-stage" out
  tmp_work="$(mktemp -d)"
  zip_path="${tmp_work}/${mod}.zip"
  build_module_zip "${apex_file}" "${zip_path}"
  want="$(sha256sum "${zip_path}" | cut -d' ' -f1)"

  # Root owns the 0700 staging directory so the shell user can never tamper
  # with the zip between the digest check and magisk --install-module.
  as_root "rm -rf ${stage} && mkdir -p ${stage} && chmod 700 ${stage}" >/dev/null
  "${ADB}" -s "${serial}" shell "su -c 'cat > ${stage}/${mod}.zip'" < "${zip_path}"
  got="$(as_root "sha256sum ${stage}/${mod}.zip" | cut -d' ' -f1)"
  if [[ "${got}" != "${want}" ]]; then
    as_root "rm -rf ${stage}" >/dev/null || true
    die "staged ${mod}.zip sha256 ${got} did not match local ${want}; not installing"
  fi
  out="$("${ADB}" -s "${serial}" shell "su -c 'magisk --install-module ${stage}/${mod}.zip'" 2>&1 | tr -d '\r' || true)"
  printf '%s\n' "${out}" | sed 's/^/  /'
  as_root "rm -rf ${stage}" >/dev/null || true

  as_root "test -d /data/adb/modules/${mod} || test -d /data/adb/modules_update/${mod}" >/dev/null 2>&1 || \
    die "Magisk did not stage ${mod}. Nothing else was changed."
  say "staged   ${mod} (activates on next reboot; L3 provisions automatically on first DRM playback)"
}

case "${mode}" in
  dry)
    require_pins
    if [[ -n "${apex_file}" ]]; then
      say "would: verify local Widevine APEX ${apex_file} against release.lock"
    else
      say "would: download and verify ${widevine_apex_name} into ${cache_dir}"
    fi
    say "would: extract and SHA-256 verify apex_manifest.pb, android.hardware.drm-service.widevine, and libcrypto.so"
    say "would: build ${mod}.zip, stage it in root-owned 0700 /data/adb/sugar-widevine-stage, verify its staged SHA-256, and install via Magisk"
    ;;
  build)
    require_pins
    ensure_apex
    build_module_zip "${apex_file}" "${build_zip}"
    ;;
  check)
    do_check
    ;;
  remove)
    do_remove
    ;;
  install)
    do_install
    ;;
esac
