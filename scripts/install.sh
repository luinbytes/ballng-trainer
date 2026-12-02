#!/usr/bin/env bash
# Install, uninstall or package the ballmg_trainer mod.
set -euo pipefail

usage() {
  echo "usage: scripts/install.sh [--copy | --link | --uninstall | --zip]" >&2
  exit 2
}

die() {
  echo "error: $*" >&2
  exit 1
}

mode=copy
case "${1:-}" in
  "" | --copy) ;;
  --link) mode="link" ;;
  --uninstall) mode=uninstall ;;
  --zip) mode=zip ;;
  *) usage ;;
esac
[ "$#" -le 1 ] || usage

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mod="$repo/mod"
marker=".ballmg_trainer_copy"

[ -d "$mod" ] || die "mod directory not found: $mod"

if [ "$mode" = zip ]; then
  command -v zip >/dev/null 2>&1 || die "zip is not installed"
  out="$repo/dist/ballmg_trainer.zip"
  mkdir -p "$repo/dist"
  rm -f "$out"
  (cd "$mod" && zip -qrX "$out" .)
  echo "built $out"
  exit 0
fi

user_dir="${BEAMNG_USER_DIR:-$HOME/.local/share/BeamNG/BeamNG.drive/current}"
[ -d "$user_dir" ] || die "BeamNG user folder not found: $user_dir (set BEAMNG_USER_DIR)"
unpacked="$user_dir/mods/unpacked"
target="$unpacked/ballmg_trainer"

# True if $target is a symlink that points inside this repo.
is_repo_link() {
  [ -L "$target" ] || return 1
  case "$(readlink "$target")" in
    "$repo"/*) return 0 ;;
    *) return 1 ;;
  esac
}

# True if $target is a real directory (not a symlink) carrying our marker.
is_marked_copy() {
  [ -d "$target" ] && [ ! -L "$target" ] && [ -f "$target/$marker" ]
}

remove_ours() {
  if is_repo_link; then
    rm -f "$target"
  elif is_marked_copy; then
    rm -rf "${target:?}"
  else
    return 1
  fi
}

refuse() {
  die "$target exists and was not created by this script (not a symlink into $repo, no $marker marker); not touching it"
}

case "$mode" in
  uninstall)
    if [ ! -e "$target" ] && [ ! -L "$target" ]; then
      echo "nothing to uninstall: $target does not exist"
      exit 0
    fi
    remove_ours || refuse
    echo "removed $target"
    ;;
  link)
    mkdir -p "$unpacked"
    if [ -e "$target" ] || [ -L "$target" ]; then
      remove_ours || refuse
    fi
    ln -s "$mod" "$target"
    echo "linked $target -> $mod"
    echo "warning: the game ignores and deletes this link if $repo is outside the paths Steam's container can see" >&2
    ;;
  copy)
    mkdir -p "$unpacked"
    if [ -e "$target" ] || [ -L "$target" ]; then
      remove_ours || refuse
    fi
    mkdir "$target"
    cp -a "$mod/." "$target/"
    : > "$target/$marker"
    echo "copied $mod to $target"
    ;;
esac
