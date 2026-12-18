# Shared setup and helpers for the sandbox-safe unit suites in tests/unit/.
#
# `nix` and `nix-shell` are stubs (tests/stubs), put first on PATH, so these
# suites have no network access and never run real nix.
# shellcheck disable=SC2034,SC2154

unit_setup() {
  repo=$(cd "$(dirname "${BATS_TEST_FILENAME}")/../.." && pwd)
  stubs=$repo/tests/stubs
  fixtures=$repo/tests/fixtures
  ndce_bin=${NDCE_BIN:-$repo/bin/nix-devshell-cached-exports}

  export PATH="$stubs:$PATH"

  home=$BATS_TEST_TMPDIR/home
  mkdir -p "$home"
  export HOME=$home
  export XDG_CACHE_HOME=$BATS_TEST_TMPDIR/cache
  mkdir -p "$XDG_CACHE_HOME"
  export XDG_CONFIG_HOME=$BATS_TEST_TMPDIR/config
  user_config=$XDG_CONFIG_HOME/nix-devshell-cached-exports/config.toml

  export STUB_NIX_LOG=$BATS_TEST_TMPDIR/stub-nix.log
  : >"$STUB_NIX_LOG"
  unset STUB_NIX_SLEEP

  # The command's capture runs under `env -i` with only NDCE_PASSTHROUGH
  # surviving into it, so STUB_NIX_LOG/STUB_NIX_SLEEP would otherwise never
  # reach the stub. Override with the documented default plus those 2, rather
  # than relying on the (test-only) names happening to match an existing prefix
  # like XDG_*.
  export NDCE_PASSTHROUGH="HOME USER LOGNAME PATH TERM LANG LC_* TZ NIX_PATH NIX_CONFIG NIX_USER_CONF_FILES NIX_SSL_CERT_FILE SSL_CERT_FILE NIX_REMOTE SSH_AUTH_SOCK GIT_SSH GIT_SSH_COMMAND XDG_* TMPDIR STUB_NIX_LOG STUB_NIX_SLEEP"

  export GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
  export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

  unset TMPDIR TMP TEMP TEMPDIR
  # The per-worktree build variables a seed test asserts on, which the
  # shell running the tests may have from git-worktree-manager.
  unset WORKTREE_MANAGER_BUILD_ROOT WORKTREE_MANAGER_BUILD_DIR WORKTREE_MANAGER_EXPORTED \
    CARGO_BUILD_BUILD_DIR CARGO_TARGET_DIR
  # A load in the shell running the tests (this repo's own devshell, say)
  # would make the first load here take its environment back out.
  unset "${!__NDCE_@}"
}

ndce() {
  bash "$ndce_bin" "$@"
}

# Copies fixture $1 into $BATS_TEST_TMPDIR/proj (or $2, if given), commits it
# with a local git identity, and sets $proj to the (symlink-resolved) result.
load_fixture() {
  local name=$1 dest=${2:-$BATS_TEST_TMPDIR/proj}
  mkdir -p "$dest"
  cp -R "$fixtures/$name/." "$dest/"
  # The files just copied, hidden and nested ones too, to commit by name.
  local -a copied
  mapfile -d '' copied < <(cd "$fixtures/$name" && find . \( -type f -o -type l \) -print0)
  (cd "$dest" && git init -q -b main && git add -- "${copied[@]}" && git commit -q -m init)
  proj=$(cd -P "$dest" && pwd)
}

nix_log_lines() {
  wc -l <"$STUB_NIX_LOG" | tr -d ' '
}

# Replaces the loaded fixture's stub-env.sh with $1 and commits it.
set_stub_env() {
  printf '%s\n' "$1" >"$proj/stub-env.sh"
  (cd "$proj" && git add -- stub-env.sh && git commit -q -m stub-env)
}

# Copies stub-env fixture $1 into the loaded project's stub-env.sh and commits it.
use_stub_env() {
  cp "$fixtures/stub-envs/$1" "$proj/stub-env.sh"
  (cd "$proj" && git add -- stub-env.sh && git commit -q -m stub-env)
}

# Writes a git-initialised project at $proj whose flake.nix holds $1.
make_flake() {
  proj=$BATS_TEST_TMPDIR/proj
  mkdir -p "$proj"
  printf '%s\n' "$1" >"$proj/flake.nix"
  (cd "$proj" && git init -q -b main && git add -- flake.nix && git commit -q -m init)
  proj=$(cd -P "$proj" && pwd)
  cd "$proj" || return
}

key() {
  run ndce --print-key
  [ "$status" -eq 0 ]
  printf '%s' "$output"
}

# Captures fixture $1 in $proj, each further argument an empty file
# committed in its root first, then adds a worktree of it as $wt on
# branch wt-branch, cd'd into.
captured_with_worktree() {
  load_fixture "$1"
  cd "$proj" || return
  if [ "$#" -gt 1 ]; then
    touch -- "${@:2}"
    git add -- "${@:2}" && git commit -q -m markers
  fi
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  wt=$BATS_TEST_TMPDIR/worktree
  git -C "$proj" worktree add -q "$wt" -b wt-branch
  wt=$(cd -P "$wt" && pwd)
  cd "$wt" || return
}
