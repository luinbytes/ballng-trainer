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

# install creates the symlink (and mods/unpacked)
"$install" >/dev/null 2>&1
check "install creates symlink" link_ok

# re-install is idempotent
check "re-install exits 0" "$install"
check "re-install keeps symlink" link_ok

# refuses to clobber a foreign directory
"$install" --uninstall >/dev/null 2>&1
mkdir "$target"
echo keep > "$target/mine.txt"
if "$install" >/dev/null 2>&1; then bad "refuses foreign dir (exit code)"; else ok "refuses foreign dir (exit code)"; fi
check "foreign dir untouched after install" test -f "$target/mine.txt"
if "$install" --copy >/dev/null 2>&1; then bad "refuses foreign dir for --copy"; else ok "refuses foreign dir for --copy"; fi
check "foreign dir untouched after --copy" test -f "$target/mine.txt"

# --uninstall leaves a foreign directory alone
if "$install" --uninstall >/dev/null 2>&1; then bad "uninstall refuses foreign dir"; else ok "uninstall refuses foreign dir"; fi
check "foreign dir untouched after uninstall" test -f "$target/mine.txt"
rm -rf "${target:?}"

# --copy then --uninstall removes only the marked copy
"$install" --copy >/dev/null 2>&1
# shellcheck disable=SC2016 # single quotes intentional: inner bash expands $1
check "--copy makes real dir with marker" bash -c '[ -d "$1" ] && [ ! -L "$1" ] && [ -f "$1/.ballmg_trainer_copy" ] && [ -f "$1/lua/ge/extensions/fake.lua" ]' _ "$target"
check "--copy re-run replaces marked copy" "$install" --copy
mkdir -p "$tmp/user/mods/unpacked/other_mod"
"$install" --uninstall >/dev/null 2>&1
check "--uninstall removes marked copy" test ! -e "$target"
check "--uninstall leaves other mods" test -d "$tmp/user/mods/unpacked/other_mod"

# --uninstall removes the symlink but not the repo
"$install" >/dev/null 2>&1
"$install" --uninstall >/dev/null 2>&1
check "--uninstall removes symlink" test ! -L "$target"
check "--uninstall keeps repo mod/" test -f "$repo/mod/lua/ge/extensions/fake.lua"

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
