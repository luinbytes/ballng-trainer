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
real_mod="$(realpath "$mod")"
work=""
trap '[ -z "$work" ] || rm -rf "${work:?}"' EXIT

if [ "$mode" = zip ]; then
  command -v zip >/dev/null 2>&1 || die "zip is not installed"
  dist="$repo/dist"
  [ ! -L "$dist" ] || die "$dist is a symlink; not writing through it"
  [ ! -e "$dist" ] || [ -d "$dist" ] || die "$dist exists and is not a directory"
  mkdir -p "$dist"
  work="$(mktemp -d "$dist/.build.XXXXXX")" || die "cannot create a temp directory in $dist"
  (cd "$mod" && zip -qrX "$work/out.zip" .)
  mv -fT "$work/out.zip" "$dist/ballmg_trainer.zip"
  echo "built $dist/ballmg_trainer.zip"
  exit 0
fi

user_dir="${BEAMNG_USER_DIR:-$HOME/.local/share/BeamNG/BeamNG.drive/current}"
[ -d "$user_dir" ] || die "BeamNG user folder not found: $user_dir (set BEAMNG_USER_DIR)"
unpacked="$user_dir/mods/unpacked"
target="$unpacked/ballmg_trainer"

# True if $target is a symlink to this repo's mod/ (resolved, or dangling with the exact text we write).
is_repo_link() {
  [ -L "$target" ] || return 1
  [ "$(readlink "$target")" = "$mod" ] || [ "$(readlink -f "$target")" = "$real_mod" ]
}

# Marker path of $target if it is a plain (non-symlink) marker file, else empty.
marker_value() {
  [ -f "$target/$marker" ] && [ ! -L "$target/$marker" ] && cat "$target/$marker"
}

# True if $target is a real directory (not a symlink) whose marker names this repo's mod/.
is_marked_copy() {
  [ -d "$target" ] && [ ! -L "$target" ] && [ "$(marker_value)" = "$real_mod" ]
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
  local other=""
  [ ! -d "$target" ] || [ -L "$target" ] || other="$(marker_value || true)"
  if [ -n "$other" ]; then
    die "$target is a copy installed from another checkout ($other); not touching it"
  fi
  die "$target exists and was not created by this script (not a link to $real_mod, no valid $marker marker); not touching it"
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
      is_repo_link || is_marked_copy || refuse
    fi
    work="$(mktemp -d "$unpacked/.ballmg_trainer.XXXXXX")" || die "cannot create a temp directory in $unpacked"
    cp -a "$mod/." "$work/"
    printf '%s\n' "$real_mod" > "$work/$marker"
    if [ -e "$target" ] || [ -L "$target" ]; then
      remove_ours || refuse
    fi
    mv -T "$work" "$target"
    work=""
    echo "copied $mod to $target"
    ;;
esac
