#!/usr/bin/env bash
# Prove verify-release.sh and make-release.sh against a throwaway key.
#
# Nothing here touches the real release key or the real release.lock: the two
# scripts are copied into a temporary tree with their own lock, their own
# artifacts and a key generated for this run. Every case asserts the outcome,
# and the refusals assert the reason as well.
#
# Usage: scripts/test-verify-release.sh

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

command -v minisign >/dev/null 2>&1 || {
  echo "minisign is not installed, so this suite cannot run. Install it; a skipped security check is not a pass." >&2
  exit 1
}

pass=0
fail=0
ok()  { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

mkdir -p "${work}/scripts" "${work}/release"
cp "${here}/verify-release.sh" "${here}/make-release.sh" "${work}/scripts/"

key="${work}/throwaway.key"
minisign -G -E -W -s "${key}" -p "${work}/release/minisign.pub" >/dev/null 2>&1 || {
  echo "could not generate a throwaway key" >&2; exit 1;
}

sha() { sha256sum "$1" | cut -d' ' -f1; }

# The release this lock describes.
mkdir -p "${work}/current"
printf 'alpha current\n' > "${work}/current/alpha.zip"
printf 'beta current\n'  > "${work}/current/beta.zip"

# An older release: same file names, different bytes.
mkdir -p "${work}/old"
printf 'alpha older\n' > "${work}/old/alpha.zip"
printf 'beta older\n'  > "${work}/old/beta.zip"

cat > "${work}/release/release.lock" <<EOF
release_id=test-release-1
driver_a_zip=alpha.zip
driver_a_sha256=$(sha "${work}/current/alpha.zip")
driver_b_zip=beta.zip
driver_b_sha256=$(sha "${work}/current/beta.zip")
EOF

sign_manifest() { # dir, release_id, then "name digest" pairs as arguments
  local dir="$1" id="$2" pair name digest
  shift 2
  {
    printf '# release_id=%s\n' "${id}"
    for pair in "$@"; do
      name="${pair%% *}"
      digest="${pair##* }"
      printf '%s  %s\n' "${digest}" "${name}"
    done
  } > "${dir}/SHA256SUMS"
  minisign -Sm "${dir}/SHA256SUMS" -s "${key}" -l -x "${dir}/SHA256SUMS.minisig" >/dev/null 2>&1
}

verify_refused() { # label, wanted substring, dir
  local label="$1" want="$2" dir="$3" rc=0
  bash "${work}/scripts/verify-release.sh" "${dir}" > "${work}/out" 2>&1 || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    bad "${label}: verified, expected a refusal"
  elif ! grep -q "${want}" "${work}/out"; then
    bad "${label}: refused, but not with '${want}'"
    sed 's/^/      /' "${work}/out" | tail -3
  else
    ok "${label}"
  fi
}

make_refused() { # label, wanted substring, dir
  local label="$1" want="$2" dir="$3" rc=0
  MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${dir}" > "${work}/out" 2>&1 || rc=$?
  if [[ "${rc}" -eq 0 ]]; then
    bad "${label}: signed, expected a refusal"
  elif ! grep -q "${want}" "${work}/out"; then
    bad "${label}: refused, but not with '${want}'"
    sed 's/^/      /' "${work}/out" | tail -3
  else
    ok "${label}"
  fi
}

# 1. The release the lock describes, signed by make-release.sh, verifies.
if MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${work}/current" > "${work}/out" 2>&1; then
  if bash "${work}/scripts/verify-release.sh" "${work}/current" > "${work}/out" 2>&1; then
    ok "the current release verifies"
  else
    bad "the current release did not verify"
    sed 's/^/      /' "${work}/out" | tail -3
  fi
else
  bad "make-release.sh refused the current release"
  sed 's/^/      /' "${work}/out" | tail -3
fi

# 2. A signed manifest from an older release, same key, same release id.
sign_manifest "${work}/old" test-release-1 \
  "alpha.zip $(sha "${work}/old/alpha.zip")" \
  "beta.zip $(sha "${work}/old/beta.zip")"
verify_refused "an older signed manifest is refused" "describes a different release" "${work}/old"

# 3. A manifest that lists a file the lock does not pin.
mkdir -p "${work}/extra"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/extra/"
printf 'gamma\n' > "${work}/extra/gamma.zip"
sign_manifest "${work}/extra" test-release-1 \
  "alpha.zip $(sha "${work}/extra/alpha.zip")" \
  "beta.zip $(sha "${work}/extra/beta.zip")" \
  "gamma.zip $(sha "${work}/extra/gamma.zip")"
verify_refused "an unpinned file in the manifest is refused" "does not pin it" "${work}/extra"

# 4. A manifest that leaves out a pinned artifact.
mkdir -p "${work}/partial"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/partial/"
sign_manifest "${work}/partial" test-release-1 \
  "alpha.zip $(sha "${work}/partial/alpha.zip")"
verify_refused "an incomplete release is refused" "does not list it" "${work}/partial"

# 5. make-release.sh refuses to sign a directory holding an unpinned file.
make_refused "signing an unpinned file is refused" "does not pin" "${work}/extra"

# 6. make-release.sh refuses to sign a directory missing a pinned artifact.
mkdir -p "${work}/missing"
cp "${work}/current/alpha.zip" "${work}/missing/"
make_refused "signing an incomplete release is refused" "does not contain it" "${work}/missing"

# 7. A payload changed after signing.
mkdir -p "${work}/tampered"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/tampered/"
MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${work}/tampered" >/dev/null 2>&1
printf 'x' >> "${work}/tampered/beta.zip"
verify_refused "a tampered payload is refused" "manifest says" "${work}/tampered"

# 8. The manifest itself changed after signing.
mkdir -p "${work}/resigned"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/resigned/"
MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${work}/resigned" >/dev/null 2>&1
sed -i 's/^# release_id=.*/# release_id=test-release-2/' "${work}/resigned/SHA256SUMS"
verify_refused "an edited manifest is refused" "does not verify" "${work}/resigned"

# 9. A correctly signed manifest for another release id.
# (The manifest is hand-signed here: make-release.sh would refuse this directory.)
mkdir -p "${work}/otherid"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/otherid/"
sign_manifest "${work}/otherid" test-release-2 \
  "alpha.zip $(sha "${work}/otherid/alpha.zip")" \
  "beta.zip $(sha "${work}/otherid/beta.zip")"
verify_refused "another release id is refused" "release.lock pins" "${work}/otherid"

# 10. make-release.sh refuses bytes that are not the pinned ones.
mkdir -p "${work}/wrongbytes"
cp "${work}/current/alpha.zip" "${work}/wrongbytes/"
printf 'beta but not the pinned bytes\n' > "${work}/wrongbytes/beta.zip"
make_refused "signing bytes the lock does not pin is refused" "Update the lock before signing" "${work}/wrongbytes"

# 11. No signature at all.
mkdir -p "${work}/unsigned"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/unsigned/"
MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${work}/unsigned" >/dev/null 2>&1
rm -f "${work}/unsigned/SHA256SUMS.minisig"
verify_refused "a missing signature is refused" "is missing" "${work}/unsigned"

# 12. A pinned artifact whose _zip value ends in .apk is signed and verified.
printf 'release-signed application\n' > "${work}/current/app.apk"
cat >> "${work}/release/release.lock" <<EOF
toolbox_apk_zip=app.apk
toolbox_apk_sha256=$(sha "${work}/current/app.apk")
EOF
mkdir -p "${work}/apk"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/current/app.apk" "${work}/apk/"
if MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${work}/apk" > "${work}/out" 2>&1; then
  if bash "${work}/scripts/verify-release.sh" "${work}/apk" > "${work}/out" 2>&1 && \
     grep -q '^ok  app.apk$' "${work}/out"; then
    ok "a pinned .apk artifact is signed and verified"
  else
    bad "a pinned .apk artifact did not verify"
    sed 's/^/      /' "${work}/out" | tail -3
  fi
else
  bad "make-release.sh refused a pinned .apk artifact"
  sed 's/^/      /' "${work}/out" | tail -3
fi

# 13. An .apk changed after signing is rejected.
mkdir -p "${work}/apk-tampered"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/current/app.apk" "${work}/apk-tampered/"
MINISIGN_SECRET_KEY="${key}" bash "${work}/scripts/make-release.sh" "${work}/apk-tampered" >/dev/null 2>&1
printf 'tampered\n' >> "${work}/apk-tampered/app.apk"
verify_refused "a tampered .apk is refused" "manifest says" "${work}/apk-tampered"

# 14. A signed manifest whose .apk digest disagrees with the lock is rejected.
mkdir -p "${work}/apk-lock-mismatch"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/current/app.apk" "${work}/apk-lock-mismatch/"
sign_manifest "${work}/apk-lock-mismatch" test-release-1 \
  "alpha.zip $(sha "${work}/apk-lock-mismatch/alpha.zip")" \
  "beta.zip $(sha "${work}/apk-lock-mismatch/beta.zip")" \
  "app.apk $(sha "${work}/old/beta.zip")"
verify_refused "an .apk digest that disagrees with the lock is refused" "describes a different release" "${work}/apk-lock-mismatch"

# 15. make-release.sh refuses .apk bytes that are not the pinned ones.
mkdir -p "${work}/apk-wrongbytes"
cp "${work}/current/alpha.zip" "${work}/current/beta.zip" "${work}/apk-wrongbytes/"
printf 'application bytes the lock does not pin\n' > "${work}/apk-wrongbytes/app.apk"
make_refused "signing .apk bytes the lock does not pin is refused" "Update the lock before signing" "${work}/apk-wrongbytes"

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
