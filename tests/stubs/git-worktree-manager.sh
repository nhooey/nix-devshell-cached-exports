#!/usr/bin/env bash
# Test stub for `git-worktree-manager` used by tests/unit/seeding.bats.
#
# Supports `env --shell sh` in an environment without WORKTREE_MANAGER_EXPORTED,
# logging each call to $HOME/git-worktree-manager.log and printing the build
# root, worktree build dir, unset Cargo build vars, and WORKTREE_MANAGER_EXPORTED.
# Control files under $HOME override behavior:
#   git-worktree-manager.fail    exit 1 with an error on stderr
#   git-worktree-manager.target  quoted CARGO_TARGET_DIR value to emit
#   git-worktree-manager.list    replacement WORKTREE_MANAGER_EXPORTED value
#   git-worktree-manager.extra   extra lines printed after the exports
set -euo pipefail

[ "$*" = "env --shell sh" ] || exit 64
[ -z "${WORKTREE_MANAGER_EXPORTED+set}" ] || exit 65
echo "git-worktree-manager env in $PWD" >>"$HOME/git-worktree-manager.log"
if [ -e "$HOME/git-worktree-manager.fail" ]; then
  echo "git-worktree-manager stub: failing" >&2
  exit 1
fi
root=$HOME/builds
dir=$root/wt/${PWD##*/}-$(printf '%s' "$PWD" | sha256sum | cut -c1-8)
printf "export WORKTREE_MANAGER_BUILD_ROOT='%s'\n" "$root"
printf "export WORKTREE_MANAGER_BUILD_DIR='%s'\n" "$dir"
listed=
if [ -z "${CARGO_BUILD_BUILD_DIR+set}" ]; then
  printf "export CARGO_BUILD_BUILD_DIR='%s'\n" "$root/shared/cargo-build"
  listed=CARGO_BUILD_BUILD_DIR
fi
if [ -z "${CARGO_TARGET_DIR+set}" ]; then
  if [ -e "$HOME/git-worktree-manager.target" ]; then
    printf "export CARGO_TARGET_DIR=%s\n" "$(cat "$HOME/git-worktree-manager.target")"
  else
    printf "export CARGO_TARGET_DIR='%s'\n" "$dir/target"
  fi
  listed=${listed:+$listed:}CARGO_TARGET_DIR
fi
if [ -e "$HOME/git-worktree-manager.list" ]; then
  listed=$(cat "$HOME/git-worktree-manager.list")
fi
printf "export WORKTREE_MANAGER_EXPORTED='%s'\n" "$listed"
if [ -e "$HOME/git-worktree-manager.extra" ]; then
  cat "$HOME/git-worktree-manager.extra"
fi
