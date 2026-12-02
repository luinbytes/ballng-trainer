#!/usr/bin/env bash
# Self-check for scripts/install.sh. Uses temp dirs only; never touches the real BeamNG folder.
set -uo pipefail

src="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/install.sh"
tmp="$(mktemp -d)" || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then echo "mktemp -d failed" >&2; exit 1; fi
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

# marker must be a plain file naming this repo's mod/; symlinked or foreign markers are refused
repo2="$tmp/repo2"
mkdir -p "$repo2/scripts" "$repo2/mod/lua"
cp "$src" "$repo2/scripts/install.sh"
echo "-- other" > "$repo2/mod/lua/other.lua"
"$repo2/scripts/install.sh" >/dev/null 2>&1
check "other checkout installs its own copy" test -f "$target/lua/other.lua"
for args in "" "--copy" "--link" "--uninstall"; do
  # shellcheck disable=SC2086 # empty ARGS must expand to nothing
  refuses "other checkout's copy refused (${args:-default})" $args
  check "other checkout's copy untouched (${args:-default})" test -f "$target/lua/other.lua"
done
msg="$("$install" 2>&1)"
if [[ "$msg" == *"$(realpath "$repo2/mod")"* ]]; then ok "refusal names marker path"; else bad "refusal names marker path"; fi
"$repo2/scripts/install.sh" --uninstall >/dev/null 2>&1

mkdir "$target"
echo keep > "$target/mine.txt"
realmod="$(realpath "$repo/mod")"
echo "$realmod" > "$tmp/marker_real"
ln -s "$tmp/marker_real" "$target/.ballmg_trainer_copy"
for args in "" "--link" "--uninstall"; do
  # shellcheck disable=SC2086 # empty ARGS must expand to nothing
  refuses "symlinked marker refused (${args:-default})" $args
  check "symlinked marker untouched (${args:-default})" test -f "$target/mine.txt"
done
rm -rf "${target:?}"

# symlinks that merely look like ours are foreign
mkdir -p "$tmp/other/mod"
touch "$repo/README.md"
for dest in "$repo/README.md" "$repo/../other/mod" "$repo/nonexistent"; do
  ln -s "$dest" "$target"
  for args in "" "--link" "--uninstall"; do
    # shellcheck disable=SC2086 # empty ARGS must expand to nothing
    refuses "link to ${dest#"$tmp"/} refused (${args:-default})" $args
    check "link to ${dest#"$tmp"/} untouched (${args:-default})" test "$(readlink "$target")" = "$dest"
  done
  rm -f "$target"
done

# a differently spelled link that resolves to our mod/ is ours
ln -s "$repo/../repo/mod" "$target"
check "resolving link is replaced by copy" "$install"
check "resolving link became marked copy" copy_ok
"$install" --uninstall >/dev/null 2>&1
check "uninstall removes marked copy" test ! -e "$target"

# a failing copy keeps the previous install intact and leaves no temp dir
"$install" >/dev/null 2>&1
shim="$tmp/shim"
mkdir "$shim"
printf '#!/bin/sh\nexit 1\n' > "$shim/cp"
chmod +x "$shim/cp"
echo "-- new" > "$repo/mod/lua/ge/extensions/fake.lua"
if PATH="$shim:$PATH" "$install" >/dev/null 2>&1; then bad "failing copy exits non-zero"; else ok "failing copy exits non-zero"; fi
check "failing copy keeps previous install owned" copy_ok
check "failing copy keeps previous file content" grep -qx -- "-- fake" "$target/lua/ge/extensions/fake.lua"
no_temp() { ! compgen -G "$tmp/user/mods/unpacked/.[!.]*" >/dev/null; }
check "failing copy leaves no temp dir" no_temp
check "retry after failed copy succeeds" "$install"
check "retry installs new content" grep -qx -- "-- new" "$target/lua/ge/extensions/fake.lua"
echo "-- fake" > "$repo/mod/lua/ge/extensions/fake.lua"
"$install" --uninstall >/dev/null 2>&1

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

# a failing zip keeps the previous archive byte-identical
cp "$repo/dist/ballmg_trainer.zip" "$tmp/prev.zip"
printf '#!/bin/sh\nexit 1\n' > "$shim/zip"
chmod +x "$shim/zip"
if PATH="$shim:$PATH" "$install" --zip >/dev/null 2>&1; then bad "failing zip exits non-zero"; else ok "failing zip exits non-zero"; fi
check "failing zip keeps previous archive" cmp "$repo/dist/ballmg_trainer.zip" "$tmp/prev.zip"
check "failing zip leaves no temp files" test "$(ls -A "$repo/dist")" = "ballmg_trainer.zip"

# --zip refuses a dist symlink or a dist file
rm -rf "${repo:?}/dist"
mkdir "$tmp/realdist"
ln -s "$tmp/realdist" "$repo/dist"
refuses "--zip refuses dist symlink" --zip
check "--zip wrote nothing through dist symlink" test -z "$(ls -A "$tmp/realdist")"
rm -f "$repo/dist"
touch "$repo/dist"
refuses "--zip refuses dist file" --zip

[ "$fails" -eq 0 ]
