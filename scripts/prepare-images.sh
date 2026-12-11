#!/usr/bin/env bash
# Prepare the pinned Sugar 1 stock restore and LineageOS flash images.
# shellcheck disable=SC2154 # pinned values are assigned by release/release.lock
set -euo pipefail

script="${BASH_SOURCE[0]}"
case "${script}" in
  */*) script_dir="${script%/*}" ;;
  *) script_dir="." ;;
esac
here="$(cd "${script_dir}" && pwd -P)"
repo="$(cd "${here}/.." && pwd -P)"
lock="${repo}/release/release.lock"

usage() {
  printf '%s\n' \
    'Usage:' \
    '  scripts/prepare-images.sh --ota OTA.zip --gsi GSI.tar.gz --out DIR' \
    '  scripts/prepare-images.sh --ota OTA.zip --ota-only --out DIR' \
    '  scripts/prepare-images.sh --gsi GSI.tar.gz --gsi-only --out DIR' \
    '' \
    'Optional: --lock FILE (defaults to release/release.lock)' \
    'Verifies every input and output against the lock before accepting it.'
}

die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }

ota=""
gsi=""
out=""
mode="full"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ota) [[ $# -ge 2 ]] || die "--ota needs a file"; ota="$2"; shift 2 ;;
    --gsi) [[ $# -ge 2 ]] || die "--gsi needs a file"; gsi="$2"; shift 2 ;;
    --out) [[ $# -ge 2 ]] || die "--out needs a directory"; out="$2"; shift 2 ;;
    --lock) [[ $# -ge 2 ]] || die "--lock needs a file"; lock="$2"; shift 2 ;;
    --ota-only) [[ "${mode}" == "full" ]] || die "--ota-only and --gsi-only are mutually exclusive"; mode="ota"; shift ;;
    --gsi-only) [[ "${mode}" == "full" ]] || die "--ota-only and --gsi-only are mutually exclusive"; mode="gsi"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[[ -n "${out}" ]] || { usage >&2; die "--out DIR is required"; }
case "${mode}" in
  full)
    [[ -n "${ota}" && -n "${gsi}" ]] || die "both --ota and --gsi are required (or select --ota-only or --gsi-only)"
    ;;
  ota)
    [[ -n "${ota}" ]] || die "--ota OTA.zip is required with --ota-only"
    [[ -z "${gsi}" ]] || die "--gsi cannot be combined with --ota-only"
    ;;
  gsi)
    [[ -n "${gsi}" ]] || die "--gsi GSI.tar.gz is required with --gsi-only"
    [[ -z "${ota}" ]] || die "--ota cannot be combined with --gsi-only"
    ;;
esac

for tool in python3 lz4 sha256sum; do
  command -v "${tool}" >/dev/null 2>&1 || die "required tool not found: ${tool}"
done
[[ -f "${lock}" ]] || die "missing ${lock}: no image is pinned"
# shellcheck source=../release/release.lock
source "${lock}"

ota_keys=(
  stock_ota_sha256 stock_ota_bytes
  stock_system_img_sha256 stock_system_img_bytes
  stock_vendor_boot_sha256 stock_vbmeta_sha256 stock_vbmeta_system_sha256
  stock_init_boot_sha256 stock_init_boot_bytes
  vendor_boot_gsi_sha256 vendor_boot_gsi_bytes
  vbmeta_disabled_sha256 vbmeta_system_disabled_sha256
)
gsi_keys=(gsi_archive_sha256 gsi_archive_bytes system_img_sha256 system_img_bytes)
required_keys=()
case "${mode}" in
  full) required_keys=("${ota_keys[@]}" "${gsi_keys[@]}") ;;
  ota) required_keys=("${ota_keys[@]}") ;;
  gsi) required_keys=("${gsi_keys[@]}") ;;
esac
for key in "${required_keys[@]}"; do
  [[ -n "${!key:-}" ]] || die "${lock} does not pin ${key}"
done
for key in "${ota_keys[@]}" "${gsi_keys[@]}" \
           stock_vendor_boot_bytes stock_vbmeta_bytes stock_vbmeta_system_bytes \
           vbmeta_disabled_bytes vbmeta_system_disabled_bytes; do
  if [[ -n "${!key:-}" ]]; then export "${key?}"; fi
done

verify_input() {
  local label="$1" file="$2" want_bytes="$3" want_sha="$4"
  local got_bytes got_sha digest_line
  [[ -f "${file}" ]] || die "${label} is missing: ${file}"
  if ! got_bytes="$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]))' "${file}")"; then
    die "cannot read ${label} size: ${file}"
  fi
  [[ "${got_bytes}" == "${want_bytes}" ]] || \
    die "${label} size ${got_bytes}, release.lock pins ${want_bytes}"
  if ! digest_line="$(sha256sum "${file}")"; then
    die "cannot hash ${label}: ${file}"
  fi
  read -r got_sha _ <<< "${digest_line}"
  [[ "${got_sha}" == "${want_sha}" ]] || \
    die "${label} sha256 ${got_sha}, release.lock pins ${want_sha}"
}

case "${mode}" in
  full)
    verify_input "stock OTA" "${ota}" "${stock_ota_bytes}" "${stock_ota_sha256}"
    verify_input "GSI archive" "${gsi}" "${gsi_archive_bytes}" "${gsi_archive_sha256}"
    ;;
  ota) verify_input "stock OTA" "${ota}" "${stock_ota_bytes}" "${stock_ota_sha256}" ;;
  gsi) verify_input "GSI archive" "${gsi}" "${gsi_archive_bytes}" "${gsi_archive_sha256}" ;;
esac

python3 - "${mode}" "${ota}" "${gsi}" "${out}" <<'PY'
import bz2
import hashlib
import lzma
import os
from pathlib import Path
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile

CHUNK = 4 * 1024 * 1024
mode, ota_path, gsi_path, out_arg = sys.argv[1:]
out = Path(out_arg)
temps = set()


class Stopped(Exception):
    pass


def env(name, default=""):
    value = os.environ.get(name, default)
    if value == "" and default == "":
        raise Stopped(f"release.lock does not pin {name}")
    return value


def optional_env(name):
    value = os.environ.get(name, "")
    return int(value) if value else None


def align(value, alignment):
    return (value + alignment - 1) & -alignment


def file_digest(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(CHUNK), b""):
            digest.update(chunk)
    return digest.hexdigest()


def matches(path, want_sha, want_bytes=None):
    if not path.is_file():
        return False
    if want_bytes is not None and path.stat().st_size != want_bytes:
        return False
    return file_digest(path) == want_sha


def cached(path, want_sha, want_bytes, label):
    if matches(path, want_sha, want_bytes):
        print(f"ok  (cached) {label}")
        return True
    return False


def new_temp(final):
    fd, name = tempfile.mkstemp(prefix=f".{final.name}.", suffix=".tmp", dir=final.parent)
    os.close(fd)
    path = Path(name)
    temps.add(path)
    return path


def lz4_version():
    proc = subprocess.run(["lz4", "--version"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return proc.stdout.decode(errors="replace").strip()


def finish(temp, final, want_sha, want_bytes, label, note_lz4=False, known_sha=None, known_bytes=None):
    try:
        got_bytes = known_bytes if known_bytes is not None else temp.stat().st_size
        if want_bytes is not None and got_bytes != want_bytes:
            raise Stopped(f"{label}: size {got_bytes}, release.lock pins {want_bytes}")
        got_sha = known_sha if known_sha is not None else file_digest(temp)
        if got_sha != want_sha:
            extra = f"; lz4 --version: {lz4_version()}" if note_lz4 else ""
            raise Stopped(
                f"{label}: sha256 {got_sha}, release.lock pins {want_sha}{extra}; "
                "refusing the unverified image"
            )
        os.replace(temp, final)
        temps.discard(temp)
        print(f"ok  {label}")
    except Exception:
        temps.discard(temp)
        try:
            temp.unlink()
        except FileNotFoundError:
            pass
        raise


def fields(data):
    pos = 0
    while pos < len(data):
        start = pos
        key, pos = read_varint(data, pos)
        number, wire = key >> 3, key & 7
        if number == 0:
            raise Stopped("payload manifest contains field zero")
        if wire == 0:
            value, pos = read_varint(data, pos)
        elif wire == 1:
            if pos + 8 > len(data):
                raise Stopped("truncated 64-bit protobuf field")
            value = data[pos:pos + 8]
            pos += 8
        elif wire == 2:
            size, pos = read_varint(data, pos)
            if pos + size > len(data):
                raise Stopped("truncated length-delimited protobuf field")
            value = data[pos:pos + size]
            pos += size
        elif wire == 5:
            if pos + 4 > len(data):
                raise Stopped("truncated 32-bit protobuf field")
            value = data[pos:pos + 4]
            pos += 4
        else:
            raise Stopped(f"unsupported protobuf wire type {wire} at offset {start}")
        yield number, value


def read_varint(data, pos):
    value = 0
    shift = 0
    while True:
        if pos >= len(data) or shift >= 70:
            raise Stopped("truncated or oversized protobuf varint")
        byte = data[pos]
        pos += 1
        value |= (byte & 0x7f) << shift
        if not byte & 0x80:
            return value, pos
        shift += 7


def single_field(data, number, default=None):
    found = [value for field, value in fields(data) if field == number]
    if len(found) > 1:
        raise Stopped(f"payload protobuf repeats field {number}")
    return found[0] if found else default


def parse_extent(data):
    start = single_field(data, 1)
    count = single_field(data, 2)
    if start is None or count is None:
        raise Stopped("payload destination extent lacks start_block or num_blocks")
    return start, count


def parse_operation(data):
    kind = single_field(data, 1)
    offset = single_field(data, 2)
    length = single_field(data, 3)
    if kind is None:
        raise Stopped("payload operation has no type")
    extents = [parse_extent(value) for field, value in fields(data) if field == 6]
    if not extents:
        raise Stopped("payload operation has no destination extent")
    return kind, offset, length, extents


def parse_partition(data):
    name = single_field(data, 1)
    info = single_field(data, 7)
    if name is None or info is None:
        raise Stopped("partition update lacks a name or new_partition_info")
    size = single_field(info, 1)
    if size is None:
        raise Stopped("partition update lacks new_partition_info.size")
    operations = [parse_operation(value) for field, value in fields(data) if field == 8]
    return name.decode(), size, operations


class ExtentWriter:
    def __init__(self, stream, extents, block_size, output_size):
        self.stream = stream
        self.spans = []
        total = 0
        for start, count in extents:
            offset = start * block_size
            length = count * block_size
            if offset > output_size:
                raise Stopped("payload destination extent starts beyond the partition")
            length = min(length, output_size - offset)
            if length:
                self.spans.append((offset, length))
                total += length
        if total == 0:
            raise Stopped("payload operation has no writable destination bytes")
        self.index = 0
        self.offset = self.spans[0][0]
        self.left = self.spans[0][1]
        self.stream.seek(self.offset)
        self.remaining = total

    def write(self, data):
        view = memoryview(data)
        while view:
            if self.left == 0:
                self.index += 1
                if self.index >= len(self.spans):
                    raise Stopped("payload operation expands beyond its destination extents")
                self.offset, self.left = self.spans[self.index]
                self.stream.seek(self.offset)
            amount = min(len(view), self.left)
            self.stream.write(view[:amount])
            view = view[amount:]
            self.left -= amount
            self.remaining -= amount

    def done(self):
        return self.remaining == 0


def extract_operation(stream, data_base, operation, writer):
    kind, offset, length, _ = operation
    if kind == 6:
        zeroes = b"\0" * CHUNK
        while not writer.done():
            writer.write(zeroes[:min(CHUNK, writer.remaining)])
        return
    if kind not in (0, 1, 8):
        raise Stopped(f"unsupported payload operation type {kind}")
    if offset is None or length is None:
        raise Stopped("payload data operation lacks data_offset or data_length")
    stream.seek(data_base + offset)
    if kind == 0:
        remaining = length
        while remaining:
            data = stream.read(min(CHUNK, remaining))
            if not data:
                raise Stopped("truncated REPLACE operation in payload.bin")
            writer.write(data)
            remaining -= len(data)
    else:
        decompressor = bz2.BZ2Decompressor() if kind == 1 else lzma.LZMADecompressor()
        remaining = length
        while True:
            if decompressor.needs_input:
                if remaining == 0:
                    break
                data = stream.read(min(CHUNK, remaining))
                if not data:
                    raise Stopped("truncated compressed operation in payload.bin")
                remaining -= len(data)
            else:
                data = b""
            output = decompressor.decompress(data, CHUNK)
            writer.write(output)
            if decompressor.eof:
                if remaining != 0 or decompressor.unused_data:
                    raise Stopped("compressed payload operation has trailing data")
                break
    if not writer.done():
        raise Stopped(f"payload operation type {kind} produced too little data")


def open_payload(path):
    try:
        archive = zipfile.ZipFile(path)
    except zipfile.BadZipFile as error:
        raise Stopped(f"bad OTA zip: {error}") from error
    infos = [info for info in archive.infolist() if info.filename == "payload.bin"]
    if len(infos) != 1:
        archive.close()
        raise Stopped("OTA zip must contain exactly one payload.bin")
    info = infos[0]
    if info.compress_type != zipfile.ZIP_STORED:
        archive.close()
        raise Stopped("payload.bin must be ZIP_STORED")
    stream = archive.open(info, "r")
    stream.close()
    archive.close()
    with open(path, "rb") as local:
        local.seek(info.header_offset)
        header = local.read(30)
        if len(header) != 30 or header[:4] != b"PK\x03\x04":
            raise Stopped("payload.bin has no valid local file header")
        name_length, extra_length = struct.unpack_from("<HH", header, 26)
        payload_offset = info.header_offset + 30 + name_length + extra_length
        local.seek(payload_offset)
        fixed = local.read(24)
        if len(fixed) != 24:
            raise Stopped("truncated payload.bin header")
        magic, version, manifest_size, signature_size = struct.unpack(">4sQQI", fixed)
        if magic != b"CrAU" or version != 2:
            raise Stopped("payload.bin is not a CrAU v2 payload")
        manifest = local.read(manifest_size)
        if len(manifest) != manifest_size:
            raise Stopped("truncated payload manifest")
    stream.close()
    return manifest, payload_offset + 24 + manifest_size + signature_size


def extract_stock():
    stock = out / "stock"
    images = out / "images"
    stock.mkdir(parents=True, exist_ok=True)
    images.mkdir(parents=True, exist_ok=True)
    specs = {
        "system": ("system.img", "stock_system_img_sha256", "stock_system_img_bytes"),
        "vendor_boot": ("vendor_boot.img", "stock_vendor_boot_sha256", "stock_vendor_boot_bytes"),
        "vbmeta": ("vbmeta.img", "stock_vbmeta_sha256", "stock_vbmeta_bytes"),
        "vbmeta_system": ("vbmeta_system.img", "stock_vbmeta_system_sha256", "stock_vbmeta_system_bytes"),
        "init_boot": ("init_boot.img", "stock_init_boot_sha256", "stock_init_boot_bytes"),
    }
    wanted = {}
    for partition, (filename, sha_key, bytes_key) in specs.items():
        final = stock / filename
        want_sha = env(sha_key)
        want_bytes = optional_env(bytes_key)
        label = f"stock/{filename}"
        if not cached(final, want_sha, want_bytes, label):
            wanted[partition] = (final, want_sha, want_bytes, label)
    if wanted:
        manifest, data_base = open_payload(Path(ota_path))
        block_size = 4096
        partitions = {}
        for number, value in fields(manifest):
            if number == 3:
                if not isinstance(value, int):
                    raise Stopped("payload block_size is not a varint")
                block_size = value
            elif number == 13:
                name, size, operations = parse_partition(value)
                if name in specs:
                    if name in partitions:
                        raise Stopped(f"payload repeats partition {name}")
                    partitions[name] = (size, operations)
        if block_size <= 0:
            raise Stopped("payload block_size is invalid")
        for partition, (final, want_sha, want_bytes, label) in wanted.items():
            if partition not in partitions:
                raise Stopped(f"payload.bin does not contain {partition}")
            size, operations = partitions[partition]
            temp = new_temp(final)
            try:
                with open(ota_path, "rb") as payload, temp.open("w+b") as output:
                    output.truncate(size)
                    for operation in operations:
                        writer = ExtentWriter(output, operation[3], block_size, size)
                        extract_operation(payload, data_base, operation, writer)
                        if not writer.done():
                            raise Stopped(f"{partition} operation did not fill its destination")
                finish(temp, final, want_sha, want_bytes, label)
            except Exception:
                if temp in temps:
                    temps.discard(temp)
                    temp.unlink(missing_ok=True)
                raise
    for source_name, target_name, sha_key, bytes_key in [
        ("vbmeta.img", "vbmeta_disabled.img", "vbmeta_disabled_sha256", "vbmeta_disabled_bytes"),
        ("vbmeta_system.img", "vbmeta_system_disabled.img", "vbmeta_system_disabled_sha256", "vbmeta_system_disabled_bytes"),
    ]:
        final = images / target_name
        want_sha = env(sha_key)
        want_bytes = optional_env(bytes_key)
        label = f"images/{target_name}"
        if cached(final, want_sha, want_bytes, label):
            continue
        result = disable_vbmeta((stock / source_name).read_bytes())
        temp = new_temp(final)
        temp.write_bytes(result)
        finish(temp, final, want_sha, want_bytes, label)
    final = images / "vendor_boot_gsi.img"
    want_sha = env("vendor_boot_gsi_sha256")
    want_bytes = optional_env("vendor_boot_gsi_bytes")
    label = "images/vendor_boot_gsi.img"
    if not cached(final, want_sha, want_bytes, label):
        result = patch_vendor_boot((stock / "vendor_boot.img").read_bytes())
        temp = new_temp(final)
        temp.write_bytes(result)
        finish(temp, final, want_sha, want_bytes, label, note_lz4=True)


def disable_vbmeta(source):
    if len(source) < 256 or source[:4] != b"AVB0":
        raise Stopped("stock vbmeta lacks AVB0 magic")
    auth_size = struct.unpack_from(">Q", source, 12)[0]
    desc_offset = struct.unpack_from(">Q", source, 96)[0]
    desc_size = struct.unpack_from(">Q", source, 104)[0]
    rollback = struct.unpack_from(">Q", source, 112)[0]
    start = 256 + auth_size + desc_offset
    end = start + desc_size
    if end > len(source):
        raise Stopped("stock vbmeta descriptor block is truncated")
    order = {0: 0, 4: 1, 2: 2, 1: 3, 3: 4}
    chunks = []
    pos = start
    while pos < end:
        if pos + 16 > end:
            raise Stopped("stock vbmeta has a truncated descriptor header")
        tag, size = struct.unpack_from(">QQ", source, pos)
        if tag not in order:
            raise Stopped(f"stock vbmeta has unsupported descriptor tag {tag}")
        if pos + 16 + size > end:
            raise Stopped("stock vbmeta has a truncated descriptor payload")
        chunks.append((order[tag], source[pos:pos + 16 + size]))
        pos += 16 + size
    descriptors = b"".join(chunk for _, chunk in sorted(chunks, key=lambda item: item[0]))
    aux_size = align(len(descriptors), 64)
    header = bytearray(256)
    struct.pack_into(">4sIIQQI", header, 0, b"AVB0", 1, 0, 0, aux_size, 0)
    struct.pack_into(
        ">QQQQQQQII", header, 64, len(descriptors), 0, len(descriptors), 0, 0,
        len(descriptors), rollback, 3, 0,
    )
    header[128:128 + 13] = b"avbtool 1.4.0"
    image = bytes(header) + descriptors + b"\0" * (aux_size - len(descriptors))
    return image + b"\0" * (align(len(image), 4096) - len(image))


def run_lz4(arguments, data):
    proc = subprocess.run(["lz4", *arguments], input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        message = proc.stderr.decode(errors="replace").strip()
        raise Stopped(f"lz4 {' '.join(arguments)} failed: {message}")
    return proc.stdout


def patch_fstab(archive):
    output = bytearray()
    pos = 0
    removed = 0
    targets = 0
    trailer = False
    while pos < len(archive):
        if pos + 110 > len(archive) or archive[pos:pos + 6] != b"070701":
            raise Stopped("vendor ramdisk is not a complete newc cpio stream")
        try:
            file_size = int(archive[pos + 54:pos + 62], 16)
            name_size = int(archive[pos + 94:pos + 102], 16)
        except ValueError as error:
            raise Stopped("vendor ramdisk has a non-hex newc header") from error
        if name_size < 1:
            raise Stopped("vendor ramdisk has an empty newc name")
        name_at = pos + 110
        data_at = align(name_at + name_size, 4)
        end = align(data_at + file_size, 4)
        if end > len(archive):
            raise Stopped("vendor ramdisk has a truncated newc entry")
        name = archive[name_at:name_at + name_size - 1]
        if name == b"first_stage_ramdisk/fstab.qcom":
            targets += 1
            kept = []
            for line in archive[data_at:data_at + file_size].splitlines(keepends=True):
                if line.startswith((b"system_ext ", b"product ")):
                    removed += 1
                else:
                    kept.append(line)
            data = b"".join(kept)
            header = bytearray(archive[pos:pos + 110])
            header[54:62] = f"{len(data):08x}".encode()
            entry = bytes(header) + archive[name_at:data_at] + data
            entry += b"\0" * (align(len(entry), 4) - len(entry))
            output += entry
        else:
            output += archive[pos:end]
        pos = end
        if name == b"TRAILER!!!":
            output += archive[pos:]
            trailer = True
            break
    if not trailer:
        raise Stopped("vendor ramdisk has no TRAILER!!! entry")
    if targets != 1 or removed != 2:
        raise Stopped(
            f"fstab.qcom must occur once and contain exactly 2 system_ext/product lines "
            f"(found {targets}, removed {removed})"
        )
    return bytes(output)


def patch_vendor_boot(source):
    if len(source) < 2128 or source[:8] != b"VNDRBOOT":
        raise Stopped("vendor_boot lacks VNDRBOOT magic")
    if struct.unpack_from("<I", source, 8)[0] != 4:
        raise Stopped("vendor_boot header version is not 4")
    page = struct.unpack_from("<I", source, 12)[0]
    ramdisk_size = struct.unpack_from("<I", source, 24)[0]
    header_size, dtb_size, _dtb_addr = struct.unpack_from("<IIQ", source, 2096)
    table_size, table_count, _entry_size, bootconfig_size = struct.unpack_from("<IIII", source, 2112)
    if page < 2128 or header_size < 2128 or page > len(source) or table_count != 1 or table_size < 4:
        raise Stopped("vendor_boot v4 page size or ramdisk table is invalid")
    ramdisk_at = align(header_size, page)
    dtb_at = align(ramdisk_at + ramdisk_size, page)
    table_at = align(dtb_at + dtb_size, page)
    bootconfig_at = align(table_at + table_size, page)
    if bootconfig_at + bootconfig_size > len(source):
        raise Stopped("vendor_boot sections are truncated")
    ramdisk = source[ramdisk_at:ramdisk_at + ramdisk_size]
    archive = run_lz4(["-d", "-c"], ramdisk)
    patched = patch_fstab(archive)
    new_ramdisk = run_lz4(["-l", "-12", "-c"], patched)
    header = bytearray(source[:ramdisk_at])
    struct.pack_into("<I", header, 24, len(new_ramdisk))
    table = bytearray(source[table_at:table_at + table_size])
    struct.pack_into("<I", table, 0, len(new_ramdisk))
    dtb = source[dtb_at:dtb_at + dtb_size]
    bootconfig = source[bootconfig_at:bootconfig_at + bootconfig_size]

    def section(data):
        return data + b"\0" * (align(len(data), page) - len(data))

    return bytes(header) + section(new_ramdisk) + section(dtb) + section(table) + section(bootconfig)


def extract_gsi():
    images = out / "images"
    images.mkdir(parents=True, exist_ok=True)
    final = images / "system.img"
    want_sha = env("system_img_sha256")
    want_bytes = optional_env("system_img_bytes")
    label = "images/system.img"
    if cached(final, want_sha, want_bytes, label):
        return
    try:
        archive = tarfile.open(gsi_path, "r:*")
    except tarfile.TarError as error:
        raise Stopped(f"bad GSI archive: {error}") from error
    with archive:
        candidates = []
        for member in archive:
            name = member.name
            if name.startswith("/") or ".." in Path(name).parts:
                raise Stopped(f"GSI archive has unsafe member path: {name}")
            if not (member.isreg() or member.isdir()):
                raise Stopped(f"GSI archive has non-regular member: {name}")
            if member.isreg() and name.endswith(".img"):
                candidates.append(member)
        if len(candidates) != 1:
            raise Stopped(f"GSI archive must contain exactly one .img regular file, found {len(candidates)}")
        source = archive.extractfile(candidates[0])
        if source is None:
            raise Stopped("GSI image member cannot be read")
        temp = new_temp(final)
        digest = hashlib.sha256()
        size = 0
        try:
            with source, temp.open("wb") as output:
                while True:
                    chunk = source.read(CHUNK)
                    if not chunk:
                        break
                    output.write(chunk)
                    digest.update(chunk)
                    size += len(chunk)
            finish(
                temp, final, want_sha, want_bytes, label,
                known_sha=digest.hexdigest(), known_bytes=size,
            )
        except Exception:
            if temp in temps:
                temps.discard(temp)
                temp.unlink(missing_ok=True)
            raise


try:
    if mode in ("full", "ota"):
        extract_stock()
    if mode in ("full", "gsi"):
        extract_gsi()
except Stopped as error:
    print(f"STOPPED: {error}", file=sys.stderr)
    sys.exit(1)
except Exception as error:
    print(f"STOPPED: {type(error).__name__}: {error}", file=sys.stderr)
    sys.exit(1)
finally:
    for temp in temps:
        try:
            temp.unlink()
        except FileNotFoundError:
            pass
PY
