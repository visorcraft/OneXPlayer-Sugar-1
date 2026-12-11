#!/usr/bin/env bash
# Catch the bug class that broke fix-nav-bar-bottom.sh: a script that stages a
# file under /data/adb and then moves it with adb pull or adb push. Both run as
# the shell user, which cannot traverse /data/adb at all, so the step fails with
# Permission denied every time it runs and the change silently never lands.
#
# The device-side path is usually a variable, so assignments in the same file
# are resolved before deciding. A pull or push from /system is fine: the shell
# user can read that. Heredoc bodies are skipped: they are device-side shell or
# file content, where adb does not exist.
#
# Usage: scripts/test-staging-paths.sh

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
assign_re='^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
move_re='("\$\{ADB\}"|\badb)[[:space:]]+(pull|push)[[:space:]]'
heredoc_re="<<-?[[:space:]]*[\"']?([A-Za-z_][A-Za-z0-9_]*)[\"']?[[:space:]]*$"

violations() { # file, prints one line per violation
  local f="$1" l in_heredoc="" name val n remote i j pass lineno=0
  local -a lines=() nums=() words=()
  local -A rootonly=()

  # Read the file once, dropping heredoc bodies and remembering real line numbers.
  while IFS= read -r l || [[ -n "${l}" ]]; do
    lineno=$(( lineno + 1 ))
    if [[ -n "${in_heredoc}" ]]; then
      if [[ "${l}" =~ ^[[:space:]]*${in_heredoc}[[:space:]]*$ ]]; then in_heredoc=""; fi
      continue
    fi
    if [[ "${l}" =~ ${heredoc_re} ]]; then
      in_heredoc="${BASH_REMATCH[1]}"
      continue
    fi
    lines+=("${l}")
    nums+=("${lineno}")
  done < "${f}"

  if (( ${#lines[@]} > 0 )); then
    # Which variables hold a path under /data/adb, following references.
    for pass in 1 2 3; do
      for i in "${!lines[@]}"; do
        l="${lines[i]}"
        [[ "${l}" =~ ^[[:space:]]*# ]] && continue
        if [[ "${l}" =~ ${assign_re} ]]; then
          name="${BASH_REMATCH[1]}"
          val="${BASH_REMATCH[2]}"
          if [[ "${val}" == *"/data/adb"* ]]; then
            rootonly["${name}"]=1
            continue
          fi
          if (( ${#rootonly[@]} > 0 )); then
            for n in "${!rootonly[@]}"; do
              if [[ "${val}" == *"\${${n}}"* || "${val}" == *"\$${n}"* ]]; then
                rootonly["${name}"]=1
                break
              fi
            done
          fi
        fi
      done
    done

    # Every adb pull and adb push, checked against those variables.
    for i in "${!lines[@]}"; do
      l="${lines[i]}"
      [[ "${l}" =~ ^[[:space:]]*# ]] && continue
      [[ "${l}" =~ ${move_re} ]] || continue
      words=()
      read -ra words <<< "${l}"
      for (( j = 0; j < ${#words[@]}; j++ )); do
        if [[ "${words[j]}" == "pull" ]]; then
          remote="${words[j+1]:-}"
        elif [[ "${words[j]}" == "push" ]]; then
          remote="${words[j+2]:-}"
        else
          continue
        fi
        remote="${remote//\"/}"
        if [[ "${remote}" == *"/data/adb"* ]]; then
          printf '%s:%s: adb %s targets %s, which is under /data/adb\n' "${f}" "${nums[i]}" "${words[j]}" "${remote}"
          continue
        fi
        if (( ${#rootonly[@]} > 0 )); then
          for n in "${!rootonly[@]}"; do
            if [[ "${remote}" == *"\${${n}}"* || "${remote}" == *"\$${n}"* ]]; then
              printf '%s:%s: adb %s targets %s, which resolves under /data/adb\n' "${f}" "${nums[i]}" "${words[j]}" "${remote}"
              break
            fi
          done
        fi
      done
    done
  fi
}

pass=0
fail=0
ok()  { printf 'PASS  %s\n' "$*"; pass=$(( pass + 1 )); }
bad() { printf 'FAIL  %s\n' "$*"; fail=$(( fail + 1 )); }

# The checker is proved against a file that has the bug and one that does not,
# before it is trusted on the tree.
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

cat > "${work}/bad.sh" <<'BAD'
#!/usr/bin/env bash
stagedir=/data/adb/sugar-navbar
remote=${stagedir}/Launcher3QuickStep.patched.odex
"${ADB}" push "${work}/Launcher3QuickStep.odex" "${remote}" >/dev/null
BAD
if [[ -n "$(violations "${work}/bad.sh")" ]]; then
  ok "the checker catches a push into a root-owned staging directory"
else
  bad "the checker missed a push into a root-owned staging directory"
fi

cat > "${work}/good.sh" <<'GOOD'
#!/usr/bin/env bash
"${ADB}" pull /system/framework/framework-res.apk "${workdir}/framework-res.apk" >/dev/null
"${ADB}" shell "su -c 'cat > /data/adb/modules/x/file'" < "${src}"
GOOD
if [[ -z "$(violations "${work}/good.sh")" ]]; then
  ok "the checker accepts a pull from /system and a root write"
else
  bad "the checker flagged a legitimate script"
  violations "${work}/good.sh" | sed 's/^/      /'
fi

found=0
while IFS= read -r f; do
  hits="$(violations "${f}")"
  if [[ -n "${hits}" ]]; then
    printf '%s\n' "${hits}" | sed 's/^/      /'
    found=$(( found + 1 ))
  fi
done < <(find "${here}" -name '*.sh' -type f | sort)

if [[ "${found}" -eq 0 ]]; then
  ok "no script moves a /data/adb file with adb pull or adb push"
else
  bad "${found} script(s) move a /data/adb file with adb pull or adb push"
fi

printf '\n%s passed, %s failed\n' "${pass}" "${fail}"
[[ "${fail}" -eq 0 ]]
