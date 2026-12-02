#!/usr/bin/env bash
# Self-check for scripts/install.sh. Uses temp dirs only; never touches the real BeamNG folder.
set -uo pipefail

src="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/install.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp:?}"' EXIT

repo="$tmp/repo"
mkdir -p "$repo/scripts" "$repo/mod/lua/ge/extensions" "$repo/mod/scripts/ballmg_trainer" "$tmp/user"
cp "$src" "$repo/scripts/install.sh"
echo "-- fake" > "$repo/mod/lua/ge/extensions/fake.lua"
echo "-- fake" > "$repo/mod/scripts/ballmg_trainer/modScript.lua"

export BEAMNG_USER_DIR="$tmp/user"
install="$repo/scripts/install.sh"
target="$tmp/user/mods/unpacked/ballmg_trainer"
fails=0

ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # check NAME COMMAND...
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}

link_ok() { [ -L "$target" ] && [ "$(readlink "$target")" = "$repo/mod" ]; }
copy_ok() { [ -d "$target" ] && [ ! -L "$target" ] && [ -f "$target/.ballmg_trainer_copy" ] && [ -f "$target/lua/ge/extensions/fake.lua" ]; }
refuses() { # refuses NAME ARGS...: install exits non-zero
  local name="$1"; shift
  if "$install" "$@" >/dev/null 2>&1; then bad "$name"; else ok "$name"; fi
}

# default install makes a marked real directory (and mods/unpacked)
"$install" >/dev/null 2>&1
check "default install makes marked copy" copy_ok

# re-running refreshes changed files
echo "-- changed" > "$repo/mod/lua/ge/extensions/fake.lua"
check "re-run exits 0" "$install"
check "re-run refreshes changed file" grep -qx -- "-- changed" "$target/lua/ge/extensions/fake.lua"
check "re-run keeps marked copy" copy_ok
echo "-- fake" > "$repo/mod/lua/ge/extensions/fake.lua"

# --copy is a synonym for the default
check "--copy exits 0" "$install" --copy
check "--copy makes marked copy" copy_ok

# --link converts a marked copy to a symlink
check "--link exits 0" "$install" --link
check "--link over marked copy makes symlink" link_ok
check "--link re-run keeps symlink" "$install" --link
check "--link re-run keeps symlink target" link_ok

# default install converts our own symlink to a copy
check "default over own symlink exits 0" "$install"
check "default over own symlink makes copy" copy_ok

# --uninstall removes the marked copy but leaves other mods
mkdir -p "$tmp/user/mods/unpacked/other_mod"
"$install" --uninstall >/dev/null 2>&1
check "--uninstall removes marked copy" test ! -e "$target"
check "--uninstall leaves other mods" test -d "$tmp/user/mods/unpacked/other_mod"

# --uninstall removes the symlink but not the repo
"$install" --link >/dev/null 2>&1
"$install" --uninstall >/dev/null 2>&1
check "--uninstall removes symlink" test ! -L "$target"
check "--uninstall keeps repo mod/" test -f "$repo/mod/lua/ge/extensions/fake.lua"

# foreign directory is refused and untouched
mkdir "$target"
echo keep > "$target/mine.txt"
for args in "" "--copy" "--link" "--uninstall"; do
  # shellcheck disable=SC2086 # empty ARGS must expand to nothing
  refuses "foreign dir refused (${args:-default})" $args
  check "foreign dir untouched (${args:-default})" test -f "$target/mine.txt"
done
rm -rf "${target:?}"

# foreign symlink (pointing outside the repo) is refused and untouched
mkdir "$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$target"
for args in "" "--copy" "--link" "--uninstall"; do
  # shellcheck disable=SC2086 # empty ARGS must expand to nothing
  refuses "foreign symlink refused (${args:-default})" $args
  check "foreign symlink untouched (${args:-default})" test "$(readlink "$target")" = "$tmp/elsewhere"
done
rm -f "$target"

# missing user folder fails clearly
if BEAMNG_USER_DIR="$tmp/nope" "$install" >/dev/null 2>&1; then bad "missing user folder fails"; else ok "missing user folder fails"; fi

# --zip has lua/ at top level
"$install" --zip >/dev/null 2>&1
zip_ok() {
  local list
  list="$(unzip -Z1 "$repo/dist/ballmg_trainer.zip")" || return 1
  echo "$list" | grep -qx 'lua/ge/extensions/fake.lua' && echo "$list" | grep -qx 'scripts/ballmg_trainer/modScript.lua' && ! echo "$list" | grep -q '^mod/'
}
check "--zip has lua/ at top level" zip_ok

[ "$fails" -eq 0 ]
