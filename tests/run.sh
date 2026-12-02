#!/usr/bin/env bash
# Run every tests/*_spec.lua (luajit) and tests/*_spec.sh (bash) from the repo root.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

total=0
failed=0
shopt -s nullglob
for spec in tests/*_spec.lua tests/*_spec.sh; do
  total=$((total + 1))
  case "$spec" in
    *.lua) runner=(luajit "$spec") ;;
    *) runner=(bash "$spec") ;;
  esac
  if output="$("${runner[@]}" 2>&1)"; then
    echo "PASS $spec"
  else
    echo "FAIL $spec"
    # shellcheck disable=SC2001 # sed prefixes each line of multi-line output; parameter expansion can't
    echo "$output" | sed 's/^/    /'
    failed=$((failed + 1))
  fi
done

if [ "$total" -eq 0 ]; then
  echo "no spec files found" >&2
  exit 1
fi
echo "$((total - failed))/$total passed"
[ "$failed" -eq 0 ]
