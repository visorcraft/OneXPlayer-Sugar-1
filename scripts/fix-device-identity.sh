#!/usr/bin/env bash
# Restore the stock OneXPlayer Sugar 1 product identity systemlessly.
#
# Usage:
#   scripts/fix-device-identity.sh           install and apply live properties
#   scripts/fix-device-identity.sh --check   report module and live identity
#   scripts/fix-device-identity.sh --remove  remove the Magisk module

set -euo pipefail

mode=install
case "${1:-}" in
  --check) mode=check ;;
  --remove) mode=remove ;;
  -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; exit 2 ;;
esac
[[ "$#" -le 1 ]] || { echo "Only one option may be passed." >&2; exit 2; }

ADB="${ADB:-$(command -v adb || true)}"
if [[ -z "${ADB}" && -x /usr/bin/adb ]]; then
  ADB=/usr/bin/adb
fi
if [[ -z "${ADB}" ]]; then
  echo "adb not found. Set ADB= or install platform-tools." >&2
  exit 1
fi

mod=sugar-device-identity
moddir=/data/adb/modules/${mod}
stage=/data/adb/sugar-device-identity-stage
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

cat > "${work}/module.prop" <<'EOF'
id=sugar-device-identity
name=Sugar 1 Device Identity
version=v1.0
versionCode=1
author=visorcraft
description=Restores the stock ONEXSUGAR SUGAR 1 product identity systemlessly.
EOF

cat > "${work}/system.prop" <<'EOF'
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

root="$("${ADB}" shell su -c id 2>/dev/null | tr -d '\r' || true)"
if [[ "${root}" != *"uid=0(root)"* ]]; then
  echo "Shell is not root. Grant com.android.shell in Magisk Superuser, then run this again." >&2
  exit 1
fi

if [[ "${mode}" == "check" ]]; then
  if "${ADB}" shell "su -c 'test -d ${moddir}'" >/dev/null 2>&1; then
    echo "module   ${mod} present (${moddir})"
    if "${ADB}" shell "su -c 'test -f ${moddir}/system.prop'" >/dev/null 2>&1; then
      want="$(sha256sum "${work}/system.prop" | cut -d' ' -f1)"
      got="$("${ADB}" shell "su -c 'sha256sum ${moddir}/system.prop'" 2>/dev/null | tr -d '\r' | cut -d' ' -f1 || true)"
      if [[ "${got}" == "${want}" ]]; then
        echo "system.prop verified (12 stock Sugar 1 identity properties)"
      else
        echo "system.prop differs from the stock Sugar 1 identity"
      fi
    else
      echo "system.prop missing"
    fi
  else
    echo "module   ${mod} absent"
    echo "system.prop missing"
  fi
  for prop in ro.product.brand ro.product.manufacturer ro.product.model; do
    value="$("${ADB}" shell getprop "${prop}" | tr -d '\r')"
    printf '%s=%s\n' "${prop}" "${value}"
  done
  exit 0
fi

if [[ "${mode}" == "remove" ]]; then
  "${ADB}" shell "su -c 'rm -rf ${moddir} ${stage}'"
  echo "Removed ${moddir}. Reboot to restore the previous live identity everywhere."
  exit 0
fi

# The shell user cannot write this root-owned staging directory, so no file can
# be replaced between its digest check and the privileged install.
"${ADB}" shell "su -c 'rm -rf ${stage} && mkdir -p ${stage} && chmod 700 ${stage}'"
for file in module.prop system.prop; do
  "${ADB}" shell "su -c 'cat > ${stage}/${file}'" < "${work}/${file}"
  want="$(sha256sum "${work}/${file}" | cut -d' ' -f1)"
  got="$("${ADB}" shell "su -c 'sha256sum ${stage}/${file}'" | tr -d '\r' | cut -d' ' -f1)"
  if [[ "${got}" != "${want}" ]]; then
    echo "Staged ${file} does not match the local sha256; not installing." >&2
    "${ADB}" shell "su -c 'rm -rf ${stage}'" >/dev/null 2>&1 || true
    exit 1
  fi
done

"${ADB}" shell "su -c 'rm -rf ${moddir} && mkdir -p ${moddir} && cp ${stage}/module.prop ${stage}/system.prop ${moddir}/ && chmod 644 ${moddir}/module.prop ${moddir}/system.prop && rm -rf ${stage}'"
echo "Installed ${moddir} with the 12 stock Sugar 1 identity properties."

# resetprop updates running processes that read properties directly. Some apps
# cache the build identity at Zygote or process start, so a reboot is definitive.
"${ADB}" shell "su -c '
  if command -v resetprop >/dev/null 2>&1; then
    while IFS=\"=\" read -r prop value; do
      [ -n \"\$prop\" ] || continue
      resetprop \"\$prop\" \"\$value\" 2>/dev/null || true
    done < ${moddir}/system.prop
    echo \"resetprop applied the 12 live identity properties\"
  else
    echo \"resetprop not found; the module will apply on reboot\"
  fi
'" || true
echo "Reboot to finish installation; a reboot ensures Zygote and all apps see ONEXSUGAR SUGAR 1 permanently."
