#!/usr/bin/env bash
# Write and sign the SHA256SUMS for a release directory.
#
# The signature is what scripts/verify-release.sh checks, and that check is
# the only integrity control the release has: Magisk verifies nothing about
# a module zip. The private key never goes in this repository, and minisign
# prompts for its password: the password is never read from the environment.
#
# Usage:
#   MINISIGN_SECRET_KEY=/path/to/sugar-release.key scripts/make-release.sh DIR
#
# DIR must hold exactly the artifacts release.lock pins as <base>_zip and
# <base>_sha256 pairs, byte for byte, and nothing else: an unpinned file would
# make the manifest unverifiable, a missing pinned artifact would make the
# release incomplete, and bytes the lock does not pin would make the release
# fail verification for every user. All three are refused here rather than at
# the user's verify step.
#
# The public half has to be committed as release/minisign.pub, and the
# fingerprint belongs in the release notes so a user can compare it.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"

dir="${1:-}"
[[ -n "${dir}" ]] || { sed -n '2,16p' "$0"; exit 2; }
[[ -d "${dir}" ]] || { echo "${dir} is not a directory" >&2; exit 1; }

die() { printf 'NOT SIGNED: %s\n' "$*" >&2; exit 1; }

[[ -f "${lock}" ]] || die "missing ${lock}"
# shellcheck source=../release/release.lock
source "${lock}"
[[ -n "${release_id:-}" ]] || die "${lock} does not pin release_id"

# The same artifact map verify-release.sh builds: <base>_zip is a file name and
# <base>_sha256 its digest.
declare -A pinned
while read -r var; do
  base="${var%_zip}"
  sha_var="${base}_sha256"
  file="${!var:-}"
  want="${!sha_var:-}"
  [[ -n "${file}" && -n "${want}" ]] || continue
  pinned["${file}"]="${want}"
done < <(compgen -v | grep '_zip$' || true)

# Sign exactly the pinned artifacts and nothing else. A file the lock does not
# pin would make the manifest unverifiable for the user, and a pinned artifact
# that is missing would make the release incomplete; both are refused here
# rather than at the user's verify step.
while read -r f; do
  [[ -n "${pinned[${f}]+x}" ]] || \
    die "${dir} contains ${f}, which ${lock} does not pin. Stage only the pinned artifacts, or add a <base>_zip and <base>_sha256 pair."
done < <(find "${dir}" -maxdepth 1 -type f ! -name 'SHA256SUMS' ! -name 'SHA256SUMS.minisig' -printf '%f\n' | sort)

for f in "${!pinned[@]}"; do
  [[ -f "${dir}/${f}" ]] || die "${lock} pins ${f} but ${dir} does not contain it"
  got="$(sha256sum "${dir}/${f}" | cut -d' ' -f1)"
  [[ "${got}" == "${pinned[${f}]}" ]] || \
    die "${f}: sha256 ${got}, but ${lock} pins ${pinned[${f}]}. Update the lock before signing, or stage the pinned file."
done

command -v minisign >/dev/null 2>&1 || die "minisign is not installed"
key="${MINISIGN_SECRET_KEY:-}"
[[ -n "${key}" ]] || die "set MINISIGN_SECRET_KEY to the release private key"
[[ -f "${key}" ]] || die "${key} is not a file"

sums="${dir}/SHA256SUMS"
{
  printf '# release_id=%s\n' "${release_id}"
  find "${dir}" -maxdepth 1 -type f ! -name 'SHA256SUMS' ! -name 'SHA256SUMS.minisig' -printf '%f\n' \
    | sort | while read -r f; do
      printf '%s  %s\n' "$(sha256sum "${dir}/${f}" | cut -d' ' -f1)" "${f}"
    done
} > "${sums}"

# -x pins the signature name: minisign 2.x otherwise writes <file>.minisig2,
# which verify-release.sh does not look for. -l signs in the legacy format, so
# a minisign older than 2.0 can still verify a release. The key is Ed25519 for
# the same reason: minisign 2.0 defaults to an SLH-DSA key that nothing older
# can verify at all.
minisign -Sm "${sums}" -s "${key}" -l -x "${sums}.minisig" || die "minisign failed"
echo "wrote ${sums} and ${sums}.minisig for release ${release_id}"
echo "Commit the public half as release/minisign.pub and publish its fingerprint."
