#!/usr/bin/env bash
# Exercise the device identity installer against a synthetic root filesystem.
# The adb stand-in never contacts a device.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "${work}/bin" "${work}/device"
out="${work}/output"
commands="${work}/commands"
resetprop_log="${work}/resetprop"
: > "${commands}"
: > "${resetprop_log}"

pass=0
fail=0
ok() { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

cat > "${work}/bin/adb" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'adb %s\n' "$*" >> "${STUB_COMMANDS}"
if [[ "${1:-}" == "get-state" ]]; then
  printf 'device\n'
  exit 0
fi
[[ "${1:-}" == "shell" ]] || exit 97
shift
command="$*"
if [[ "${command}" == "su -c id" ]]; then
  if [[ "${STUB_ROOT:-1}" == "1" ]]; then
    printf 'uid=0(root) gid=0(root) groups=0(root)\n'
  else
    printf 'uid=2000(shell) gid=2000(shell)\n'
  fi
  exit 0
fi
if [[ "${command}" == getprop\ * ]]; then
  prop="${command#getprop }"
  file="${STUB_DEVICE_ROOT}/properties/${prop}"
  if [[ -f "${file}" ]]; then
    cat "${file}"
  else
    case "${prop}" in
      ro.product.brand) printf '%s\n' "${STUB_BRAND:-Lineage}" ;;
      ro.product.manufacturer) printf '%s\n' "${STUB_MANUFACTURER:-OneXPlayer}" ;;
      ro.product.model) printf '%s\n' "${STUB_MODEL:-SUGAR 1}" ;;
      *) printf '\n' ;;
    esac
  fi
  exit 0
fi
if [[ "${command}" == su\ -c\ * ]]; then
  remote="${command#su -c \'}"
  remote="${remote%\'}"
  if [[ "${STUB_TAMPER_STAGE:-0}" == "1" && "${remote}" == sha256sum* ]]; then
    printf '%064d  %s\n' 0 "${remote#sha256sum }"
    exit 0
  fi
  remote="${remote//\/data\/adb/${STUB_DEVICE_ROOT}/data/adb}"
  PATH="${STUB_BIN}:${PATH}" bash -c "${remote}"
  exit "$?"
fi
printf 'unexpected stub adb command: %s\n' "${command}" >&2
exit 97
STUB

cat > "${work}/bin/resetprop" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s=%s\n' "$1" "$2" >> "${STUB_RESETPROP_LOG}"
mkdir -p "${STUB_DEVICE_ROOT}/properties"
printf '%s\n' "$2" > "${STUB_DEVICE_ROOT}/properties/$1"
STUB
chmod 755 "${work}/bin/adb" "${work}/bin/resetprop"

cat > "${work}/expected-system.prop" <<'EOF'
ro.product.brand=ONEXSUGAR
ro.product.manufacturer=ONEXSUGAR
ro.product.model=SUGAR 1
ro.product.system.brand=ONEXSUGAR
ro.product.system.manufacturer=ONEXSUGAR
ro.product.system.model=SUGAR 1
ro.product.product.brand=ONEXSUGAR
ro.product.product.manufacturer=ONEXSUGAR
ro.product.product.model=SUGAR 1
ro.product.system_ext.brand=ONEXSUGAR
ro.product.system_ext.manufacturer=ONEXSUGAR
ro.product.system_ext.model=SUGAR 1
EOF

run_identity() {
  rc=0
  env ADB="${work}/bin/adb" STUB_BIN="${work}/bin" \
    STUB_DEVICE_ROOT="${work}/device" STUB_COMMANDS="${commands}" \
    STUB_RESETPROP_LOG="${resetprop_log}" STUB_TAMPER_STAGE="${tamper:-0}" \
    STUB_ROOT="${root:-1}" bash "${here}/fix-device-identity.sh" "$@" \
    > "${out}" 2>&1 || rc=$?
}

assert_contains() {
  local label="$1" want="$2"
  if grep -Fq -- "${want}" "${out}"; then
    ok "${label}"
  else
    bad "${label}: missing '${want}'"
    sed 's/^/      /' "${out}"
  fi
}

assert_zero_forbidden_moves() {
  local label="$1"
  if grep -Eq ' adb (push|pull) ' "${commands}" || grep -Fq '/data/local/tmp' "${commands}"; then
    bad "${label}: forbidden adb transfer or staging path"
    sed 's/^/      /' "${commands}"
  else
    ok "${label}: no adb push/pull or /data/local/tmp staging"
  fi
}

mod="${work}/device/data/adb/modules/sugar-device-identity"
stage="${work}/device/data/adb/sugar-device-identity-stage"

run_identity --check
if [[ "${rc}" -eq 0 ]]; then ok "check reports an absent module"; else bad "check absent exited ${rc}"; fi
assert_contains "absent module is named" "module   sugar-device-identity absent"
assert_contains "missing system.prop is reported" "system.prop missing"
assert_contains "live manufacturer is reported" "ro.product.manufacturer=OneXPlayer"

run_identity
if [[ "${rc}" -eq 0 ]]; then ok "install succeeds with root staging"; else bad "install exited ${rc}"; fi
if [[ -f "${mod}/module.prop" && -f "${mod}/system.prop" ]]; then
  ok "module.prop and system.prop are installed"
else
  bad "installed module files are missing"
fi
if cmp -s "${work}/expected-system.prop" "${mod}/system.prop"; then
  ok "system.prop contains exactly the 12 requested properties"
else
  bad "system.prop differs from the requested 12 properties"
fi
if [[ ! -e "${stage}" ]]; then ok "root staging is removed"; else bad "root staging remains"; fi
if [[ "$(wc -l < "${resetprop_log}")" -eq 12 ]] && \
   grep -Fq 'ro.product.model=SUGAR 1' "${resetprop_log}"; then
  ok "resetprop applies all 12 live properties with model spacing intact"
else
  bad "resetprop did not apply the expected properties"
fi
assert_contains "install gives the permanent reboot note" "reboot ensures Zygote and all apps see ONEXSUGAR SUGAR 1 permanently"

run_identity --check
assert_contains "installed module is reported" "module   sugar-device-identity present"
assert_contains "matching system.prop is verified" "system.prop verified (12 stock Sugar 1 identity properties)"
assert_contains "live fixed manufacturer is reported" "ro.product.manufacturer=ONEXSUGAR"
assert_contains "live fixed model is reported" "ro.product.model=SUGAR 1"
before="$(sha256sum "${mod}/system.prop")"
run_identity --check
after="$(sha256sum "${mod}/system.prop")"
if [[ "${before}" == "${after}" ]]; then ok "check leaves system.prop unchanged"; else bad "check modified system.prop"; fi

printf 'ro.product.vendor.brand=WRONG\n' >> "${mod}/system.prop"
before="$(sha256sum "${mod}/system.prop")"
run_identity --check
after="$(sha256sum "${mod}/system.prop")"
assert_contains "modified system.prop is reported" "system.prop differs from the stock Sugar 1 identity"
if [[ "${before}" == "${after}" ]]; then ok "mismatch check remains read-only"; else bad "mismatch check modified system.prop"; fi

run_identity
if cmp -s "${work}/expected-system.prop" "${mod}/system.prop"; then
  ok "reinstall restores the exact identity"
else
  bad "reinstall did not restore the identity"
fi

run_identity --remove
if [[ "${rc}" -eq 0 && ! -e "${mod}" ]]; then ok "remove deletes the module"; else bad "remove failed"; fi

tamper=1
run_identity
if [[ "${rc}" -ne 0 && ! -e "${mod}" ]]; then
  ok "a staged digest mismatch is refused before installation"
else
  bad "a staged digest mismatch was not safely refused"
fi
assert_contains "digest failure is explained" "does not match"
tamper=0

root=0
run_identity
if [[ "${rc}" -ne 0 && ! -e "${mod}" ]]; then ok "install without root is refused"; else bad "install without root was accepted"; fi
root=1

assert_zero_forbidden_moves "all identity operations"
printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
