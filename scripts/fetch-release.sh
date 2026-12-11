#!/usr/bin/env bash
# Download the release pinned by release.lock, then verify it before use.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/.." && pwd)"
lock="${repo}/release/release.lock"
pubkey=""
base_url=""
out_dir=""

usage() {
  cat <<'EOF'
Usage:
  scripts/fetch-release.sh [OUT_DIR] [--lock FILE] [--pubkey FILE] [--base-url URL]

Download every asset pinned in release/release.lock, together with SHA256SUMS
and SHA256SUMS.minisig, then verify the complete directory fail-closed.

Options:
  --lock FILE    Lock used to discover the release and its assets.
  --pubkey FILE  Public key passed to scripts/verify-release.sh.
  --base-url URL Release asset base URL (RELEASE_BASE_URL is also honored).
  -h, --help     Show this help.

OUT_DIR defaults to release/downloaded-RELEASE_ID inside this repository.
EOF
}

die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --lock) [[ $# -ge 2 ]] || die "--lock needs a file"; lock="$2"; shift 2 ;;
    --pubkey) [[ $# -ge 2 ]] || die "--pubkey needs a file"; pubkey="$2"; shift 2 ;;
    --base-url) [[ $# -ge 2 ]] || die "--base-url needs a URL"; base_url="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --*) die "unknown option: $1" ;;
    *)
      [[ -z "${out_dir}" ]] || die "only one OUT_DIR may be given"
      out_dir="$1"
      shift
      ;;
  esac
done

[[ -f "${lock}" ]] || die "missing ${lock}"
# shellcheck source=../release/release.lock
source "${lock}"
[[ -n "${release_id:-}" ]] || die "${lock} does not pin release_id"
[[ -n "${out_dir}" ]] || out_dir="${repo}/release/downloaded-${release_id}"
custom_base_url=0
[[ -z "${base_url}" && -z "${RELEASE_BASE_URL:-}" ]] || custom_base_url=1
[[ -n "${base_url}" ]] || base_url="${RELEASE_BASE_URL:-https://github.com/visorcraft/OneXPlayer-Sugar-1/releases/download/${release_id}}"
base_url="${base_url%/}"

for tool in curl minisign sha256sum; do
  command -v "${tool}" >/dev/null 2>&1 || die "required tool not found: ${tool}"
done

declare -A pinned=()
while read -r var; do
  base="${var%_zip}"
  sha_var="${base}_sha256"
  file="${!var:-}"
  want="${!sha_var:-}"
  [[ -n "${file}" && -n "${want}" ]] || continue
  case "${file}" in
    */*|.|..|SHA256SUMS|SHA256SUMS.minisig) die "unsafe pinned asset name in ${lock}: ${file}" ;;
  esac
  [[ "${want}" =~ ^[0-9a-fA-F]{64}$ ]] || die "${sha_var} is not a SHA-256 digest"
  pinned["${file}"]="${want,,}"
done < <(compgen -v | grep '_zip$' || true)
[[ "${#pinned[@]}" -gt 0 ]] || die "${lock} pins no <base>_zip + <base>_sha256 asset pairs"

mkdir -p "${out_dir}" || die "cannot create ${out_dir}"
stage="$(mktemp -d "${out_dir}/.fetch-release.XXXXXX")" || die "cannot create a staging directory in ${out_dir}"
cleanup() {
  rm -f "${stage}"/*.part 2>/dev/null || true
  rm -rf "${stage}"
}
trap cleanup EXIT

fetch() { # final file name, always replaces staging copy
  local name="$1" part="${stage}/$1.part" curl_err=""
  rm -f "${part}"
  if curl_err="$(curl -fsSL --retry 3 --retry-delay 2 -o "${part}" "${base_url}/${name}" 2>&1)"; then
    mv "${part}" "${stage}/${name}"
    printf 'downloaded %s\n' "${name}"
    return 0
  fi
  rm -f "${part}"
  # While the repository is private, unauthenticated curl returns 404; fall
  # back to authenticated gh when using the default GitHub release URL.
  if [[ "${custom_base_url}" -eq 0 ]] && command -v gh >/dev/null 2>&1 && \
     gh release download "${release_id}" -R visorcraft/OneXPlayer-Sugar-1 \
       --pattern "${name}" --output "${part}" >/dev/null 2>&1; then
    mv "${part}" "${stage}/${name}"
    printf 'downloaded %s (via gh)\n' "${name}"
    return 0
  fi
  rm -f "${part}"
  [[ -z "${curl_err}" ]] || printf '%s\n' "${curl_err}" >&2
  die "download failed: ${base_url}/${name}"
}

for file in "${!pinned[@]}"; do
  want="${pinned[${file}]}"
  got=""
  if [[ -f "${out_dir}/${file}" ]]; then
    got="$(sha256sum "${out_dir}/${file}" | cut -d' ' -f1)"
  fi
  if [[ "${got}" == "${want}" ]]; then
    cp "${out_dir}/${file}" "${stage}/${file}"
    printf 'cached     %s\n' "${file}"
  else
    fetch "${file}"
  fi
done
fetch SHA256SUMS
fetch SHA256SUMS.minisig

for file in "${!pinned[@]}" SHA256SUMS SHA256SUMS.minisig; do
  mv -f "${stage}/${file}" "${out_dir}/${file}"
done
rm -rf "${stage}"
trap - EXIT

verify_args=("${out_dir}")
if [[ -n "${pubkey}" ]]; then
  verify_args+=(--pubkey "${pubkey}")
fi
if ! "${here}/verify-release.sh" "${verify_args[@]}"; then
  die "release verification failed; do not use ${out_dir}"
fi
printf 'Verified release %s in %s\n' "${release_id}" "${out_dir}"
