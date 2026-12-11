#!/usr/bin/env bash
# Verify a release directory before anything in it is flashed or installed.
#
# Magisk verifies no publisher signature, so this is the only integrity
# control the release has. It fails closed: no minisign, no pinned public
# key, no signature, or one digest that does not match, and nothing is
# verified.
#
# The signed object is SHA256SUMS, which carries the release id as a comment.
# Replay is stopped by content rather than by that label: every digest in the
# manifest has to match the one release.lock pins for that file, so a signed
# manifest from an older release fails even when its id still matches.
#
# Usage:
#   scripts/verify-release.sh DIR
#   scripts/verify-release.sh DIR --pubkey FILE

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"

dir="${1:-}"
pubkey="${repo}/release/minisign.pub"
[[ -n "${dir}" ]] || { sed -n '2,18p' "$0"; exit 2; }
shift || true
while [[ $# -gt 0 ]]; do
  case "$1" in
    --pubkey) pubkey="${2:-}"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

die() { printf 'NOT VERIFIED: %s\n' "$*" >&2; exit 1; }

[[ -d "${dir}" ]] || die "${dir} is not a directory"
[[ -f "${lock}" ]] || die "missing ${lock}"
# shellcheck source=../release/release.lock
source "${lock}"
[[ -n "${release_id:-}" ]] || die "${lock} does not pin release_id"

# release.lock pins each release artifact as a <base>_zip (file name) and
# <base>_sha256 (digest) pair. The manifest is checked against those pinned
# digests and not only against itself, so a signed manifest from another
# release cannot pass here just because its own files match its own digests.
declare -A pinned
while read -r var; do
  base="${var%_zip}"
  sha_var="${base}_sha256"
  file="${!var:-}"
  want="${!sha_var:-}"
  [[ -n "${file}" && -n "${want}" ]] || continue
  pinned["${file}"]="${want}"
done < <(compgen -v | grep '_zip$' || true)

command -v minisign >/dev/null 2>&1 || \
  die "minisign is not installed, so the signature cannot be checked. Install it; there is no bypass."
[[ -f "${pubkey}" ]] || \
  die "no pinned public key at ${pubkey}. Generate the release keypair with 'minisign -G' and commit the public half."
[[ -f "${dir}/SHA256SUMS" ]] || die "${dir}/SHA256SUMS is missing"
[[ -f "${dir}/SHA256SUMS.minisig" ]] || die "${dir}/SHA256SUMS.minisig is missing"

minisign -Vm "${dir}/SHA256SUMS" -p "${pubkey}" -x "${dir}/SHA256SUMS.minisig" >/dev/null 2>&1 || \
  die "the signature over SHA256SUMS does not verify against ${pubkey}"
echo "signature ok (${pubkey})"

got_id="$(sed -n 's/^# release_id=//p' "${dir}/SHA256SUMS" | head -n 1)"
[[ -n "${got_id}" ]] || die "SHA256SUMS carries no release_id, so a signed older release could be replayed"
[[ "${got_id}" == "${release_id}" ]] || \
  die "this directory is release '${got_id}'; release.lock pins '${release_id}'"
echo "release ${got_id}"

checked=0
declare -A seen
while read -r want name; do
  [[ -n "${want}" ]] || continue
  case "${want}" in \#*) continue ;; esac
  [[ -n "${pinned[${name}]+x}" ]] || \
    die "${name} is in the manifest but ${lock} does not pin it. Add a <base>_zip and <base>_sha256 pair, or take the file out of the release."
  [[ "${want}" == "${pinned[${name}]}" ]] || \
    die "${name}: the manifest pins ${want} and ${lock} pins ${pinned[${name}]}. This manifest describes a different release."
  [[ -f "${dir}/${name}" ]] || die "${name} is listed but missing"
  got="$(sha256sum "${dir}/${name}" | cut -d' ' -f1)"
  [[ "${got}" == "${want}" ]] || die "${name}: sha256 ${got}, manifest says ${want}"
  seen["${name}"]=1
  echo "ok  ${name}"
  checked=$(( checked + 1 ))
done < "${dir}/SHA256SUMS"

[[ "${checked}" -gt 0 ]] || die "SHA256SUMS lists no files"

for f in "${!pinned[@]}"; do
  [[ -n "${seen[${f}]+x}" ]] || \
    die "${lock} pins ${f} but the manifest does not list it. The release is incomplete."
done

echo "${checked} file(s) verified against a signed manifest and against ${lock}"
