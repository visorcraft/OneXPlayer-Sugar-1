#!/usr/bin/env bash
# shellcheck disable=SC2154 # test locks assign the pinned digest variables
# Exercise prepare-images.sh entirely with synthetic, pinned inputs.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
prepare="${here}/prepare-images.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
fixtures="${work}/fixtures"
mkdir -p "${fixtures}"

for tool in python3 lz4 sha256sum; do
  command -v "${tool}" >/dev/null 2>&1 || {
    printf 'STOPPED: required test tool not found: %s\n' "${tool}" >&2
    exit 1
  }
done

python3 - "${fixtures}" <<'PY'
import bz2
import gzip
import hashlib
import lzma
import os
from pathlib import Path
import struct
import subprocess
import sys
import tarfile
import zipfile

root = Path(sys.argv[1])
BLOCK = 4096


def sha(data):
    return hashlib.sha256(data).hexdigest()


def file_sha(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def varint(value):
    out = bytearray()
    while value > 0x7f:
        out.append((value & 0x7f) | 0x80)
        value >>= 7
    out.append(value)
    return bytes(out)


def vint(field, value):
    return varint(field << 3) + varint(value)


def blob(field, value):
    return varint((field << 3) | 2) + varint(len(value)) + value


def extent(start, count):
    return vint(1, start) + vint(2, count)


def operation(kind, data, start, count):
    op = vint(1, kind) + blob(6, extent(start, count))
    if data is not None:
        op += vint(2, 0) + vint(3, len(data))
    return op


def make_payload(partitions):
    encoded = []
    data_blobs = []
    data_offset = 0
    for name, size, specs in partitions:
        update = blob(1, name.encode()) + blob(7, vint(1, size))
        for kind, raw, start, count in specs:
            if kind == 0:
                data = raw
            elif kind == 1:
                data = bz2.compress(raw)
            elif kind == 8:
                data = lzma.compress(raw)
            elif kind == 6:
                data = None
            else:
                raise AssertionError(kind)
            op = operation(kind, data, start, count)
            if data is not None:
                op_fields = op.split(vint(2, 0), 1)
                op = op_fields[0] + vint(2, data_offset) + op_fields[1]
                data_blobs.append(data)
                data_offset += len(data)
            update += blob(8, op)
        encoded.append(blob(13, update))
    manifest = vint(3, BLOCK) + b"".join(encoded)
    payload = struct.pack(">4sQQI", b"CrAU", 2, len(manifest), 0)
    payload += manifest + b"".join(data_blobs)
    return payload


def align(value, alignment):
    return (value + alignment - 1) & -alignment


def cpio_entry(name, data, ino, mode, mtime=123456):
    encoded_name = name.encode() + b"\0"
    fields = [
        ino, mode, 0, 0, 1, mtime, len(data), 0, 0, 0, 0,
        len(encoded_name), 0,
    ]
    header = b"070701" + b"".join(f"{value:08x}".encode() for value in fields)
    out = header + encoded_name
    out += b"\0" * (align(len(out), 4) - len(out))
    out += data
    out += b"\0" * (align(len(out), 4) - len(out))
    return out


def make_cpio(fstab):
    out = cpio_entry("first_stage_ramdisk", b"", 1, 0o040755)
    out += cpio_entry("first_stage_ramdisk/fstab.qcom", fstab, 2, 0o100644)
    out += cpio_entry("TRAILER!!!", b"", 0, 0)
    return out + b"\0" * 16


def lz4_compress(data):
    proc = subprocess.run(
        ["lz4", "-l", "-12", "-c"], input=data, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, check=True,
    )
    return proc.stdout


def make_vendor_boot(fstab):
    page = 4096
    header_size = 2128
    ramdisk = lz4_compress(make_cpio(fstab))
    dtb = b"synthetic-dtb"
    table_size = 108
    bootconfig = b"androidboot.synthetic=1\n"
    header = bytearray(page)
    struct.pack_into(">8s", header, 0, b"VNDRBOOT")
    struct.pack_into("<IIIII", header, 8, 4, page, 0x8000, 0x1000000, len(ramdisk))
    struct.pack_into("<IIQ", header, 2096, header_size, len(dtb), 0x1f00000)
    struct.pack_into("<IIII", header, 2112, table_size, 1, table_size, len(bootconfig))
    table = bytearray(table_size)
    struct.pack_into("<III", table, 0, len(ramdisk), 0, 1)

    def section(data):
        return data + b"\0" * (align(len(data), page) - len(data))

    return bytes(header) + section(ramdisk) + section(dtb) + section(table) + section(bootconfig)


def descriptor(tag, payload):
    return struct.pack(">QQ", tag, len(payload)) + payload


def source_vbmeta(rollback, marker):
    descriptors = [
        descriptor(3, b"kernel-" + marker),
        descriptor(0, b"property-" + marker),
        descriptor(2, b"hash-" + marker),
        descriptor(4, b"chain-" + marker),
        descriptor(1, b"hashtree-" + marker),
    ]
    desc = b"".join(descriptors)
    aux_size = align(len(desc), 64)
    header = bytearray(256)
    struct.pack_into(">4sIIQQI", header, 0, b"AVB0", 1, 0, 0, aux_size, 0)
    struct.pack_into(
        ">QQQQQQQII", header, 64, len(desc), 0, len(desc), 0, 0,
        len(desc), rollback, 0, 0,
    )
    header[128:128 + 13] = b"avbtool 1.4.0"
    image = bytes(header) + desc + b"\0" * (aux_size - len(desc))
    return image + b"\0" * (align(len(image), 4096) - len(image))


def disabled_vbmeta(source):
    auth_size = struct.unpack_from(">Q", source, 12)[0]
    desc_offset = struct.unpack_from(">Q", source, 96)[0]
    desc_size = struct.unpack_from(">Q", source, 104)[0]
    rollback = struct.unpack_from(">Q", source, 112)[0]
    start = 256 + auth_size + desc_offset
    blob_data = source[start:start + desc_size]
    chunks = []
    pos = 0
    order = {0: 0, 4: 1, 2: 2, 1: 3, 3: 4}
    while pos < len(blob_data):
        tag, size = struct.unpack_from(">QQ", blob_data, pos)
        chunks.append((order[tag], blob_data[pos:pos + 16 + size]))
        pos += 16 + size
    desc = b"".join(chunk for _, chunk in sorted(chunks, key=lambda item: item[0]))
    aux_size = align(len(desc), 64)
    header = bytearray(256)
    struct.pack_into(">4sIIQQI", header, 0, b"AVB0", 1, 0, 0, aux_size, 0)
    struct.pack_into(
        ">QQQQQQQII", header, 64, len(desc), 0, len(desc), 0, 0,
        len(desc), rollback, 3, 0,
    )
    header[128:128 + 13] = b"avbtool 1.4.0"
    image = bytes(header) + desc + b"\0" * (aux_size - len(desc))
    return image + b"\0" * (align(len(image), 4096) - len(image))


def patch_vendor_boot(source):
    page = struct.unpack_from("<I", source, 12)[0]
    ramdisk_size = struct.unpack_from("<I", source, 24)[0]
    header_size, dtb_size, _dtb_addr = struct.unpack_from("<IIQ", source, 2096)
    table_size, _table_count, _entry_size, bootconfig_size = struct.unpack_from("<IIII", source, 2112)
    ramdisk_at = align(header_size, page)
    dtb_at = align(ramdisk_at + ramdisk_size, page)
    table_at = align(dtb_at + dtb_size, page)
    bootconfig_at = align(table_at + table_size, page)
    proc = subprocess.run(
        ["lz4", "-d", "-c"],
        input=source[ramdisk_at:ramdisk_at + ramdisk_size],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    if proc.returncode != 0:
        raise RuntimeError(proc.stderr.decode())
    archive = proc.stdout
    output = bytearray()
    pos = 0
    removed = 0
    while archive[pos:pos + 6] == b"070701":
        file_size = int(archive[pos + 54:pos + 62], 16)
        name_size = int(archive[pos + 94:pos + 102], 16)
        name_at = pos + 110
        data_at = align(name_at + name_size, 4)
        end = align(data_at + file_size, 4)
        name = archive[name_at:name_at + name_size - 1]
        if name == b"first_stage_ramdisk/fstab.qcom":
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
            break
    assert removed == 2
    ramdisk = lz4_compress(bytes(output))
    header = bytearray(source[:page])
    struct.pack_into("<I", header, 24, len(ramdisk))
    table = bytearray(source[table_at:table_at + table_size])
    struct.pack_into("<I", table, 0, len(ramdisk))
    dtb = source[dtb_at:dtb_at + dtb_size]
    bootconfig = source[bootconfig_at:bootconfig_at + bootconfig_size]

    def section(data):
        return data + b"\0" * (align(len(data), page) - len(data))

    return bytes(header) + section(ramdisk) + section(dtb) + section(table) + section(bootconfig)


def make_ota(path, vendor_boot, images):
    block = lambda value: value + b"\0" * (BLOCK - len(value))
    system_specs = [
        (0, block(b"raw-system"), 0, 1),
        (1, block(b"bz2-system"), 1, 1),
        (8, block(b"xz-system"), 2, 1),
        (6, b"", 3, 1),
    ]
    partitions = [("system", BLOCK * 4, system_specs)]
    for name, image in images.items():
        partitions.append((name, len(image), [(0, image, 0, align(len(image), BLOCK) // BLOCK)]))
    payload = make_payload(partitions)
    info = zipfile.ZipInfo("payload.bin")
    info.compress_type = zipfile.ZIP_STORED
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(info, payload)


def make_gsi(path, image, member="lineage-system.img", kind="regular"):
    with tarfile.open(path, "w:gz") as archive:
        info = tarfile.TarInfo(member)
        info.mtime = 0
        if kind == "symlink":
            info.type = tarfile.SYMTYPE
            info.linkname = "../system.img"
            archive.addfile(info)
        else:
            info.size = len(image)
            import io
            archive.addfile(info, io.BytesIO(image))


def lock_text(values):
    return "".join(f"{key}={value}\n" for key, value in values.items())


fstab = (
    b"system /system ext4 ro,barrier=1\n"
    b"system_ext /system_ext ext4 ro,barrier=1\n"
    b"product /product ext4 ro,barrier=1\n"
    b"vendor /vendor ext4 ro,barrier=1\n"
)
vendor_boot = make_vendor_boot(fstab)
vbmeta = source_vbmeta(7, b"main")
vbmeta_system = source_vbmeta(9, b"system")
init_boot = b"synthetic init_boot" + b"\0" * 45
system = block = None
raw_block = lambda value: value + b"\0" * (BLOCK - len(value))
system = raw_block(b"raw-system") + raw_block(b"bz2-system") + raw_block(b"xz-system") + b"\0" * BLOCK
gsi_system = b"lineage synthetic system\n" + bytes(range(256))
images = {
    "vendor_boot": vendor_boot,
    "vbmeta": vbmeta,
    "vbmeta_system": vbmeta_system,
    "init_boot": init_boot,
}
ota = root / "ota.zip"
make_ota(ota, vendor_boot, images)
gsi = root / "gsi.tar.gz"
make_gsi(gsi, gsi_system)
values = {
    "stock_ota_sha256": file_sha(ota),
    "stock_ota_bytes": ota.stat().st_size,
    "gsi_archive_sha256": file_sha(gsi),
    "gsi_archive_bytes": gsi.stat().st_size,
    "system_img_sha256": sha(gsi_system),
    "system_img_bytes": len(gsi_system),
    "vendor_boot_gsi_sha256": sha(patch_vendor_boot(vendor_boot)),
    "vendor_boot_gsi_bytes": len(patch_vendor_boot(vendor_boot)),
    "vbmeta_disabled_sha256": sha(disabled_vbmeta(vbmeta)),
    "vbmeta_system_disabled_sha256": sha(disabled_vbmeta(vbmeta_system)),
    "stock_system_img_sha256": sha(system),
    "stock_system_img_bytes": len(system),
    "stock_vendor_boot_sha256": sha(vendor_boot),
    "stock_vbmeta_sha256": sha(vbmeta),
    "stock_vbmeta_system_sha256": sha(vbmeta_system),
    "stock_init_boot_sha256": sha(init_boot),
    "stock_init_boot_bytes": len(init_boot),
}
(root / "release.lock").write_text(lock_text(values))

bad_fstab = fstab.replace(b"system_ext ", b"system_ext_missing ")
bad_vendor_boot = make_vendor_boot(bad_fstab)
bad_ota = root / "bad-vendor-ota.zip"
bad_images = dict(images)
bad_images["vendor_boot"] = bad_vendor_boot
make_ota(bad_ota, bad_vendor_boot, bad_images)
bad_values = dict(values)
bad_values.update({
    "stock_ota_sha256": file_sha(bad_ota),
    "stock_ota_bytes": bad_ota.stat().st_size,
    "stock_vendor_boot_sha256": sha(bad_vendor_boot),
})
(root / "bad-vendor.lock").write_text(lock_text(bad_values))

for name, member, kind in [
    ("traversal", "../system.img", "regular"),
    ("symlink", "system.img", "symlink"),
]:
    archive = root / f"{name}.tar.gz"
    make_gsi(archive, gsi_system, member, kind)
    unsafe_values = dict(values)
    unsafe_values.update({
        "gsi_archive_sha256": file_sha(archive),
        "gsi_archive_bytes": archive.stat().st_size,
    })
    (root / f"{name}.lock").write_text(lock_text(unsafe_values))

for source, target in [(ota, root / "tampered-ota.zip"), (gsi, root / "tampered-gsi.tar.gz")]:
    data = bytearray(source.read_bytes())
    data[-1] ^= 1
    target.write_bytes(data)

mismatch_values = dict(values)
mismatch_values["vendor_boot_gsi_sha256"] = "0" * 64
(root / "mismatch.lock").write_text(lock_text(mismatch_values))
PY

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }
show_log() { sed 's/^/      /' "$1" >&2; }
check_file() {
  local file="$1" want_sha="$2" want_bytes="${3:-}" got_sha got_bytes
  [[ -f "${file}" ]] || { printf 'missing %s\n' "${file}" >&2; return 1; }
  got_sha="$(sha256sum "${file}")"
  got_sha="${got_sha%% *}"
  [[ "${got_sha}" == "${want_sha}" ]] || {
    printf '%s: sha256 %s, expected %s\n' "${file}" "${got_sha}" "${want_sha}" >&2
    return 1
  }
  if [[ -n "${want_bytes}" ]]; then
    got_bytes="$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]))' "${file}")"
    [[ "${got_bytes}" == "${want_bytes}" ]] || {
      printf '%s: %s bytes, expected %s\n' "${file}" "${got_bytes}" "${want_bytes}" >&2
      return 1
    }
  fi
}

run_test() {
  local name="$1"
  shift
  if "$@"; then ok "${name}"; else bad "${name}"; fi
}

test_happy_path() (
  out="${work}/full"
  "${prepare}" --ota "${fixtures}/ota.zip" --gsi "${fixtures}/gsi.tar.gz" --lock "${fixtures}/release.lock" --out "${out}" >"${work}/happy.log" 2>&1 || { show_log "${work}/happy.log"; exit 1; }
  # shellcheck disable=SC1091,SC2154
  source "${fixtures}/release.lock"
  check_file "${out}/stock/system.img" "${stock_system_img_sha256}" "${stock_system_img_bytes}" || exit 1
  check_file "${out}/stock/vendor_boot.img" "${stock_vendor_boot_sha256}" || exit 1
  check_file "${out}/stock/vbmeta.img" "${stock_vbmeta_sha256}" || exit 1
  check_file "${out}/stock/vbmeta_system.img" "${stock_vbmeta_system_sha256}" || exit 1
  check_file "${out}/stock/init_boot.img" "${stock_init_boot_sha256}" "${stock_init_boot_bytes}" || exit 1
  check_file "${out}/images/system.img" "${system_img_sha256}" "${system_img_bytes}" || exit 1
  check_file "${out}/images/vendor_boot_gsi.img" "${vendor_boot_gsi_sha256}" "${vendor_boot_gsi_bytes}" || exit 1
  check_file "${out}/images/vbmeta_disabled.img" "${vbmeta_disabled_sha256}" || exit 1
  check_file "${out}/images/vbmeta_system_disabled.img" "${vbmeta_system_disabled_sha256}" || exit 1
  python3 - "${out}" <<'PY' || exit 1
import struct
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
image = (root / "images/vendor_boot_gsi.img").read_bytes()
assert image[:8] == b"VNDRBOOT"
page = struct.unpack_from("<I", image, 12)[0]
size = struct.unpack_from("<I", image, 24)[0]
archive = subprocess.run(
    ["lz4", "-d", "-c"], input=image[page:page + size],
    stdout=subprocess.PIPE, check=True,
).stdout
pos = 0
found = False
while archive[pos:pos + 6] == b"070701":
    file_size = int(archive[pos + 54:pos + 62], 16)
    name_size = int(archive[pos + 94:pos + 102], 16)
    name_at = pos + 110
    data_at = (name_at + name_size + 3) & ~3
    end = (data_at + file_size + 3) & ~3
    name = archive[name_at:name_at + name_size - 1]
    if name == b"first_stage_ramdisk/fstab.qcom":
        data = archive[data_at:data_at + file_size]
        lines = data.splitlines(keepends=True)
        assert not any(line.startswith((b"system_ext ", b"product ")) for line in lines)
        assert any(line.startswith(b"system ") for line in lines)
        assert any(line.startswith(b"vendor ") for line in lines)
        found = True
    pos = end
    if name == b"TRAILER!!!":
        break
assert found
for filename in ["vbmeta_disabled.img", "vbmeta_system_disabled.img"]:
    data = (root / "images" / filename).read_bytes()
    assert struct.unpack_from(">I", data, 120)[0] == 3
    auth_size = struct.unpack_from(">Q", data, 12)[0]
    desc_size = struct.unpack_from(">Q", data, 104)[0]
    pos = 256 + auth_size
    end = pos + desc_size
    tags = []
    while pos < end:
        tag, size = struct.unpack_from(">QQ", data, pos)
        tags.append(tag)
        pos += 16 + size
    assert pos == end
    assert tags == [0, 4, 2, 1, 3], tags
PY
)

test_cached() (
  out="${work}/cached"
  for run in 1 2; do
    "${prepare}" --ota "${fixtures}/ota.zip" --gsi "${fixtures}/gsi.tar.gz" --lock "${fixtures}/release.lock" --out "${out}" >"${work}/cached-${run}.log" 2>&1 || { show_log "${work}/cached-${run}.log"; exit 1; }
  done
  count="$(grep -c '^ok  (cached) ' "${work}/cached-2.log")" || exit 1
  [[ "${count}" -eq 9 ]] || { printf 'expected 9 cached outputs, got %s\n' "${count}" >&2; show_log "${work}/cached-2.log"; exit 1; }
)

test_ota_only() (
  out="${work}/ota-only"
  "${prepare}" --ota "${fixtures}/ota.zip" --ota-only --lock "${fixtures}/release.lock" --out "${out}" >"${work}/ota-only.log" 2>&1 || { show_log "${work}/ota-only.log"; exit 1; }
  [[ -f "${out}/stock/init_boot.img" && -f "${out}/images/vendor_boot_gsi.img" && -f "${out}/images/vbmeta_disabled.img" && -f "${out}/images/vbmeta_system_disabled.img" ]] || exit 1
  [[ ! -e "${out}/images/system.img" ]] || exit 1
)

test_gsi_only() (
  out="${work}/gsi-only"
  "${prepare}" --gsi "${fixtures}/gsi.tar.gz" --gsi-only --lock "${fixtures}/release.lock" --out "${out}" >"${work}/gsi-only.log" 2>&1 || { show_log "${work}/gsi-only.log"; exit 1; }
  # shellcheck disable=SC1091,SC2154
  source "${fixtures}/release.lock"
  check_file "${out}/images/system.img" "${system_img_sha256}" "${system_img_bytes}" || exit 1
  [[ ! -e "${out}/stock" && ! -e "${out}/images/vendor_boot_gsi.img" ]] || exit 1
)

test_tampered_ota() (
  out="${work}/tampered-ota"
  if "${prepare}" --ota "${fixtures}/tampered-ota.zip" --ota-only --lock "${fixtures}/release.lock" --out "${out}" >"${work}/tampered-ota.log" 2>&1; then exit 1; fi
  grep -q '^STOPPED: .*OTA.*sha256' "${work}/tampered-ota.log" || { show_log "${work}/tampered-ota.log"; exit 1; }
  [[ ! -e "${out}/stock/system.img" ]] || exit 1
)

test_tampered_gsi() (
  out="${work}/tampered-gsi"
  if "${prepare}" --gsi "${fixtures}/tampered-gsi.tar.gz" --gsi-only --lock "${fixtures}/release.lock" --out "${out}" >"${work}/tampered-gsi.log" 2>&1; then exit 1; fi
  grep -q '^STOPPED: .*GSI.*sha256' "${work}/tampered-gsi.log" || { show_log "${work}/tampered-gsi.log"; exit 1; }
  [[ ! -e "${out}/images/system.img" ]] || exit 1
)

test_bad_fstab() (
  out="${work}/bad-fstab"
  if "${prepare}" --ota "${fixtures}/bad-vendor-ota.zip" --ota-only --lock "${fixtures}/bad-vendor.lock" --out "${out}" >"${work}/bad-fstab.log" 2>&1; then exit 1; fi
  grep -q '^STOPPED: .*fstab.qcom.*exactly 2' "${work}/bad-fstab.log" || { show_log "${work}/bad-fstab.log"; exit 1; }
  [[ ! -e "${out}/images/vendor_boot_gsi.img" ]] || exit 1
)

test_unsafe_gsi() (
  for kind in traversal symlink; do
    out="${work}/${kind}"
    if "${prepare}" --gsi "${fixtures}/${kind}.tar.gz" --gsi-only --lock "${fixtures}/${kind}.lock" --out "${out}" >"${work}/${kind}.log" 2>&1; then exit 1; fi
    grep -q '^STOPPED: .*GSI' "${work}/${kind}.log" || { show_log "${work}/${kind}.log"; exit 1; }
    [[ ! -e "${out}/images/system.img" ]] || exit 1
  done
)

test_output_mismatch() (
  out="${work}/mismatch"
  if "${prepare}" --ota "${fixtures}/ota.zip" --ota-only --lock "${fixtures}/mismatch.lock" --out "${out}" >"${work}/mismatch.log" 2>&1; then exit 1; fi
  grep -q '^STOPPED: .*vendor_boot_gsi.img.*sha256' "${work}/mismatch.log" || { show_log "${work}/mismatch.log"; exit 1; }
  grep -q 'lz4 --version' "${work}/mismatch.log" || { show_log "${work}/mismatch.log"; exit 1; }
  [[ ! -e "${out}/images/vendor_boot_gsi.img" ]] || exit 1
)

run_test "happy path produces and verifies all nine images" test_happy_path
run_test "second run uses all nine cached outputs" test_cached
run_test "--ota-only needs no GSI" test_ota_only
run_test "--gsi-only needs no OTA" test_gsi_only
run_test "tampered OTA is refused before extraction" test_tampered_ota
run_test "tampered GSI is refused before extraction" test_tampered_gsi
run_test "unexpected fstab is refused" test_bad_fstab
run_test "unsafe GSI members are refused" test_unsafe_gsi
run_test "prepared output digest mismatch is refused" test_output_mismatch

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
