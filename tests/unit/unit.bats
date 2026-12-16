#!/usr/bin/env bats
# Sandbox-safe unit suite for nix-devshell-cached-exports.
#
# `nix` and `nix-shell` are stubs (tests/stubs), put first on PATH, so this
# suite has no network access and never runs real nix. See CONTRACT.md,
# "Test stubs", for exactly what they do, and tests/e2e.bats for the same
# scenarios against real nix.
#
# Each test copies a fixture from tests/fixtures/ into a fresh tmpdir,
# `git init`s and commits it with a local identity (the command's cache key
# is computed from `git ls-files`), and points HOME/XDG_CACHE_HOME at the
# tmpdir so nothing touches the real machine.

bats_require_minimum_version 1.5.0

setup() {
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

  # The command's capture runs under `env -i` with only NDCE_PASSTHROUGH (or
  # its CONTRACT.md default) surviving into it, so STUB_NIX_LOG/STUB_NIX_SLEEP
  # would otherwise never reach the stub. Override with the documented
  # default plus those 2, rather than relying on the (test-only) names
  # happening to match an existing prefix like XDG_*.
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

@test "flake fixture: exports printed, exit 0, eval sets the variable" {
  load_fixture flake-minimal
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  [[ "$output" == *"export "* ]]

  eval "$output"
  [ "$FIXTURE_MINIMAL" = "1" ]
}

@test "shell.nix fixture works: nix-shell stub invoked, not nix" {
  load_fixture shell-nix
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]

  eval "$output"
  [ "$FIXTURE_SHELL_NIX" = "1" ]

  grep -q '^nix-shell ' "$STUB_NIX_LOG"
  ! grep -q '^nix ' "$STUB_NIX_LOG"
}

@test "marker written once per change; STUB_NIX_LOG counts captures" {
  load_fixture flake-hook
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$proj/marker" | tr -d ' ')" -eq 1 ]
  [ "$(nix_log_lines)" -eq 1 ]

  run ndce
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$proj/marker" | tr -d ' ')" -eq 1 ]
  [ "$(nix_log_lines)" -eq 1 ]

  echo "# a no-op comment" >>"$proj/flake.nix"
  (cd "$proj" && git add -- flake.nix marker && git commit -q -m edit)

  run ndce
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$proj/marker" | tr -d ' ')" -eq 2 ]
  [ "$(nix_log_lines)" -eq 2 ]
}

@test "a subdirectory of the root hits the same cache entry" {
  load_fixture flake-minimal
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]

  mkdir -p "$proj/sub/dir"
  cd "$proj/sub/dir"
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
}

@test "a git worktree gets its own root, cache dir, and \$PWD-derived value" {
  load_fixture flake-hook
  cd "$proj"

  run ndce --print-cache-path
  [ "$status" -eq 0 ]
  main_cache_path=$output

  wt=$BATS_TEST_TMPDIR/worktree
  git -C "$proj" worktree add -q "$wt" -b wt-branch
  wt=$(cd -P "$wt" && pwd)
  cd "$wt"

  run ndce --print-cache-path
  [ "$status" -eq 0 ]
  wt_cache_path=$output
  [ "$main_cache_path" != "$wt_cache_path" ]

  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [ "$FIXTURE_HOOK_PWD" = "$wt" ]
  # The devshell doesn't declare its worktree hooks: no seed.
  [ "$(nix_log_lines)" -eq 1 ]
  [ -e "$wt/marker" ]
}

# Captures fixture $1 in $proj, each further argument an empty file
# committed in its root first, then adds a worktree of it as $wt on
# branch wt-branch, cd'd into.
captured_with_worktree() {
  load_fixture "$1"
  cd "$proj"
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
  cd "$wt"
}

@test "a new worktree is seeded from a sibling's capture, root rewritten, worktree hook run" {
  captured_with_worktree flake-worktree

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(nix_log_lines)" -eq 1 ]
  [[ $output == "# nix-devshell-cached-exports v3 root=$wt key="* ]]
  [[ $output != *"$proj"* ]]
  eval "$output"
  [ "$FIXTURE_ROOT" = "$wt" ]
  [ "$FIXTURE_DIRS" = "$wt/sub:$wt" ]
  [ "$__NDCE_ROOT" = "$wt" ]
  # The declared hook ran in the worktree; the rest of the startup didn't.
  [ "$(cat "$wt/marker")" = hook ]
  [ ! -e "$wt/startup" ]

  # The seeded entry is this root's own: the next call is a hit.
  rm "$wt/marker"
  run ndce
  [ "$status" -eq 0 ]
  [ ! -e "$wt/marker" ]
  [ "$(nix_log_lines)" -eq 1 ]
  [ -L "$(dirname "$(ndce --print-cache-path)")/last-good" ]
}

@test "a seeded worktree gets its own GC root for the sibling's devshell" {
  export NDCE_FLAKE_SOURCE=tree
  captured_with_worktree flake-worktree
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  key=$(ndce --print-key)
  profile=$(dirname "$(ndce --print-cache-path)")/$key.profile
  [ -L "$profile" ]
  [ "$(readlink -f "$profile")" = "$proj" ]
}

# Drops from PATH each directory holding a git-worktree-manager, so a test
# sees none, whatever the machine running it has installed.
path_without_git_worktree_manager() {
  local dir kept=
  local -a dirs=()
  IFS=: read -r -a dirs <<<"$PATH"
  for dir in "${dirs[@]}"; do
    [ -x "$dir/git-worktree-manager" ] || kept+=${kept:+:}$dir
  done
  export PATH=$kept
}

@test "no seed without git-worktree-manager on PATH when the sibling had per-worktree build variables" {
  path_without_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  wt_dir=$HOME/builds/wt/worktree-$(printf '%s' "$wt" | sha256sum | cut -c1-8)

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
  eval "$output"
  [ "$WORKTREE_MANAGER_BUILD_DIR" = "$wt_dir" ]
  [ "$CARGO_TARGET_DIR" = "$wt_dir/target" ]
}

@test "a sibling without per-worktree build variables is seeded without git-worktree-manager on PATH" {
  path_without_git_worktree_manager
  captured_with_worktree flake-worktree

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  [ ! -e "$wt/startup" ]
  eval "$output"
  [ "$FIXTURE_ROOT" = "$wt" ]
  [ -z "${WORKTREE_MANAGER_BUILD_DIR+set}" ]
}

# Puts first on PATH an unrelated program named worktrees that logs each
# run to $HOME/worktrees.log.
stub_worktrees() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/worktrees" <<'EOF'
#!/usr/bin/env bash
echo "worktrees $*" >>"$HOME/worktrees.log"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/worktrees"
  export PATH=$BATS_TEST_TMPDIR/bin:$PATH
}

# Puts first on PATH a git-worktree-manager whose `env --shell sh` logs its
# run to $HOME/git-worktree-manager.log and prints what the real one prints
# for a Rust project in an environment without WORKTREE_MANAGER_EXPORTED,
# as in a seed's run: no unset lines, the build root and the worktree's
# folder, each language variable that isn't already set (one that is
# counts as a person's, since no list names it), and the list of those.
# With a $HOME/git-worktree-manager.fail file, it fails instead; a
# $HOME/git-worktree-manager.target file holds CARGO_TARGET_DIR's value as
# it prints it, quoted, a $HOME/git-worktree-manager.list file the list
# it prints in place of its own, and a $HOME/git-worktree-manager.extra
# file lines it prints after it.
stub_git_worktree_manager() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/git-worktree-manager" <<'EOF'
#!/usr/bin/env bash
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
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/git-worktree-manager"
  export PATH=$BATS_TEST_TMPDIR/bin:$PATH
}

@test "a refused seed never runs an unrelated program named worktrees" {
  path_without_git_worktree_manager
  stub_worktrees
  captured_with_worktree flake-worktree BUILD_VARIABLES

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ ! -e "$HOME/worktrees.log" ]
}

@test "a seed takes the per-worktree build variables from git-worktree-manager env" {
  stub_worktrees
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  main_hash=$(printf '%s' "$proj" | sha256sum | cut -c1-8)
  wt_dir=$HOME/builds/wt/worktree-$(printf '%s' "$wt" | sha256sum | cut -c1-8)

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(nix_log_lines)" -eq 1 ]
  [ ! -e "$wt/startup" ]
  [ "$(cat "$HOME/git-worktree-manager.log")" = "git-worktree-manager env in $wt" ]
  [ ! -e "$HOME/worktrees.log" ]
  eval "$output"
  [ "$WORKTREE_MANAGER_BUILD_DIR" = "$wt_dir" ]
  [ "$CARGO_TARGET_DIR" = "$wt_dir/target" ]
  [[ $CARGO_TARGET_DIR != *"$main_hash"* ]]
  [ "$WORKTREE_MANAGER_EXPORTED" = CARGO_BUILD_BUILD_DIR:CARGO_TARGET_DIR ]
}

@test "no seed when the sibling had per-worktree build variables but not their list" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES NO_EXPORTED_LIST

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
  [ ! -e "$HOME/git-worktree-manager.log" ]
}

@test "a failing git-worktree-manager env after a seed falls back to a full capture" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  touch "$HOME/git-worktree-manager.fail"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [[ $stderr == *"git-worktree-manager env failed"* ]]
  [[ $stderr == *"git-worktree-manager stub: failing"* ]]
}

@test "no seed from an entry holding the retired worktrees program's WORKTREE_BUILDS_SET" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree OLD_BUILDS_SET

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
  [ ! -e "$HOME/git-worktree-manager.log" ]
}

@test "a git-worktree-manager env list other than the sibling's gives a full capture, no seeded entry" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  echo CARGO_TARGET_DIR:TF_DATA_DIR >"$HOME/git-worktree-manager.list"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
  [ "$(cat "$HOME/git-worktree-manager.log")" = "git-worktree-manager env in $wt" ]
  [[ $stderr == *"git-worktree-manager env listed other variables than the sibling's entry"* ]]
  cache_file=$(ndce --print-cache-path)
  # The entry is the capture's: a seed's alone holds the unset line.
  [ "$(grep -c TF_DATA_DIR "$cache_file")" -eq 0 ]
  [ "$(grep -c '^unset WORKTREE_MANAGER_BUILD_ROOT ' "$cache_file")" -eq 0 ]
  eval "$output"
  [ "$WORKTREE_MANAGER_EXPORTED" = CARGO_BUILD_BUILD_DIR:CARGO_TARGET_DIR ]
}

@test "a seed never unsets a variable of the caller's, though the sibling's list names it" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES LIST_NAMES_TZ
  echo CARGO_BUILD_BUILD_DIR:CARGO_TARGET_DIR:TZ >"$HOME/git-worktree-manager.list"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(nix_log_lines)" -eq 1 ]
  [[ $output == *$'\n'"export TZ="* ]]
  eval "$output"
  [ "$TZ" = NDCE0 ]
}

@test "a git-worktree-manager env export of a variable of the caller's refuses the seed" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES LIST_NAMES_TZ
  echo CARGO_BUILD_BUILD_DIR:CARGO_TARGET_DIR:TZ >"$HOME/git-worktree-manager.list"
  echo "export TZ='OTHER0'" >"$HOME/git-worktree-manager.extra"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [[ $stderr == *"git-worktree-manager env printed a line other than one export of each of its own or listed variables"* ]]
  [ "$(grep -c OTHER0 "$(ndce --print-cache-path)")" -eq 0 ]
}

@test "a git-worktree-manager env export of a variable neither fixed nor listed refuses the seed" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  echo "export BASH_ENV='/tmp/injected'" >"$HOME/git-worktree-manager.extra"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [[ $stderr == *"git-worktree-manager env printed a line other than one export of each of its own or listed variables"* ]]
  [ "$(grep -c BASH_ENV "$(ndce --print-cache-path)")" -eq 0 ]
}

@test "a seed never unsets PATH, though the sibling's list names it" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES LIST_NAMES_PATH
  echo CARGO_BUILD_BUILD_DIR:CARGO_TARGET_DIR:PATH >"$HOME/git-worktree-manager.list"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(nix_log_lines)" -eq 1 ]
  unset_line=$(grep '^unset WORKTREE_MANAGER_BUILD_ROOT ' <<<"$output")
  [[ " $unset_line " == *" CARGO_TARGET_DIR "* ]]
  [[ " $unset_line " != *" PATH "* ]]
}

@test "a git-worktree-manager env line that is neither an export nor an unset refuses the seed" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  echo 'touch "$HOME/injected"' >"$HOME/git-worktree-manager.extra"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
  [[ $stderr == *"git-worktree-manager env printed a line other than one export of each of its own or listed variables"* ]]
  [ ! -e "$HOME/injected" ]
  [ "$(grep -c injected "$(ndce --print-cache-path)")" -eq 0 ]
}

@test "any git-worktree-manager env unset line refuses the seed" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  echo "unset CARGO_TARGET_DIR" >"$HOME/git-worktree-manager.extra"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [[ $stderr == *"git-worktree-manager env printed a line other than one export of each of its own or listed variables"* ]]
  [ "$(grep -c '^unset CARGO_TARGET_DIR$' "$(ndce --print-cache-path)")" -eq 0 ]
}

@test "a git-worktree-manager env export of one name twice refuses the seed" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  echo "export WORKTREE_MANAGER_EXPORTED='CARGO_BUILD_BUILD_DIR:CARGO_TARGET_DIR:TF_DATA_DIR'" \
    >"$HOME/git-worktree-manager.extra"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [[ $stderr == *"git-worktree-manager env printed a line other than one export of each of its own or listed variables"* ]]
  [ "$(grep -c TF_DATA_DIR "$(ndce --print-cache-path)")" -eq 0 ]
}

@test "a git-worktree-manager env value with a quote, escaped as it prints it, is kept" {
  stub_git_worktree_manager
  captured_with_worktree flake-worktree BUILD_VARIABLES
  cat >"$HOME/git-worktree-manager.target" <<'EOF'
'it'\''s'
EOF

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  eval "$output"
  [ "$CARGO_TARGET_DIR" = "it's" ]
}

@test "no seed when the sibling's capture holds its root other than as a path prefix" {
  load_fixture flake-worktree
  touch "$proj/ODD_ROOT"
  cd "$proj"
  run ndce
  [ "$status" -eq 0 ]
  [[ $output == *"$proj-odd"* ]]
  wt=$BATS_TEST_TMPDIR/worktree
  git -C "$proj" worktree add -q "$wt" -b wt-branch
  wt=$(cd -P "$wt" && pwd)
  cd "$wt"

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
  eval "$output"
  [ "$FIXTURE_ROOT" = "$wt" ]
  [ -z "${FIXTURE_ODD+set}" ]
}

@test "no seed for a worktree whose flake.nix differs" {
  captured_with_worktree flake-worktree
  echo "# changed in the worktree" >>"$wt/flake.nix"
  git -C "$wt" add -- flake.nix
  git -C "$wt" commit -q -m "change flake.nix"

  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
}

@test "a failing worktree hook after a seed falls back to a full capture" {
  captured_with_worktree flake-worktree
  # The hook appends to marker; a directory there makes it fail.
  mkdir "$wt/marker"

  run --separate-stderr ndce
  [ "$(nix_log_lines)" -eq 2 ]
  [[ $stderr == *"worktree hooks failed"* ]]
}

@test "--refresh in a new worktree captures in full rather than seeding" {
  captured_with_worktree flake-worktree
  run ndce --refresh
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  [ -e "$wt/startup" ]
}

@test "--forget deletes one root's cache folder, and only that one" {
  captured_with_worktree flake-worktree
  run ndce
  [ "$status" -eq 0 ]
  wt_folder=$(dirname "$(ndce --print-cache-path)")
  main_folder=$(dirname "$(ndce --dir "$proj" --print-cache-path)")
  [ -d "$wt_folder" ] && [ -d "$main_folder" ]

  run ndce --forget "$wt" --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"$wt_folder/last-good"* ]]
  [ -d "$wt_folder" ]

  cd "$BATS_TEST_TMPDIR"
  git -C "$proj" worktree remove --force "$wt"
  # Gone from disk, the root is taken as written.
  run --separate-stderr ndce --forget "$wt/"
  [ "$status" -eq 0 ]
  [[ $stderr == *"forgot $wt "* ]]
  [ ! -e "$wt_folder" ]
  [ -d "$main_folder" ]

  run --separate-stderr ndce --forget "$wt"
  [ "$status" -eq 0 ]
  [[ $stderr == *"nothing cached for $wt"* ]]
}

@test "--forget usage errors" {
  run ndce --forget
  [ "$status" -eq 2 ]
  run ndce --forget /x --refresh
  [ "$status" -eq 2 ]
  run ndce --forget /x --keep-days 3
  [ "$status" -eq 2 ]
  run ndce --forget /x --prune
  [ "$status" -eq 2 ]
}

@test "TMPDIR TMP TEMP TEMPDIR survive eval unchanged" {
  load_fixture flake-minimal
  cd "$proj"

  export TMPDIR=$BATS_TEST_TMPDIR/orig-tmpdir
  export TMP=$BATS_TEST_TMPDIR/orig-tmp
  export TEMP=$BATS_TEST_TMPDIR/orig-temp
  export TEMPDIR=$BATS_TEST_TMPDIR/orig-tempdir
  mkdir -p "$TMPDIR" "$TMP" "$TEMP" "$TEMPDIR"

  run ndce
  [ "$status" -eq 0 ]
  eval "$output"

  [ "$TMPDIR" = "$BATS_TEST_TMPDIR/orig-tmpdir" ]
  [ "$TMP" = "$BATS_TEST_TMPDIR/orig-tmp" ]
  [ "$TEMP" = "$BATS_TEST_TMPDIR/orig-temp" ]
  [ "$TEMPDIR" = "$BATS_TEST_TMPDIR/orig-tempdir" ]
}

@test "sourcing the output twice leaves PATH/XDG_DATA_DIRS without duplicates, devshell entries first" {
  load_fixture flake-path
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  out=$BATS_TEST_TMPDIR/out.sh
  printf '%s\n' "$output" >"$out"

  verify_no_dup_prepend() {
    "$1" -u -c '
      export PATH="/orig/bin:$PATH"
      export XDG_DATA_DIRS="/orig/share"
      . "$1"
      . "$1"
      case "$PATH" in
        /fixture/bin-added:*) : ;;
        *) exit 1 ;;
      esac
      case "$XDG_DATA_DIRS" in
        /fixture/share-added:*) : ;;
        *) exit 1 ;;
      esac
      [ "$(printf %s "$PATH" | tr ":" "\n" | grep -xc "/fixture/bin-added")" -eq 1 ] || exit 1
      [ "$(printf %s "$XDG_DATA_DIRS" | tr ":" "\n" | grep -xc "/fixture/share-added")" -eq 1 ] || exit 1
    ' _ "$out"
  }

  bash_bin=/bin/bash
  [ -x "$bash_bin" ] || bash_bin=bash
  run verify_no_dup_prepend "$bash_bin"
  [ "$status" -eq 0 ]

  if command -v zsh >/dev/null 2>&1; then
    run verify_no_dup_prepend zsh
    [ "$status" -eq 0 ]
  fi
}

@test "values with newline, quotes, dollar, backslash, spaces round-trip exactly" {
  load_fixture flake-minimal
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  eval "$output"

  expected=$'line one\nline "two" with '\''single'\'' quotes, a $DOLLAR, a \\backslash, and spaces'
  [ "$FIXTURE_TRICKY" = "$expected" ]
}

@test "broken project, no prior entry: empty stdout, nonzero exit, .failed marker, no .sh" {
  load_fixture flake-minimal
  cd "$proj"
  touch BROKEN
  git add -- BROKEN && git commit -q -m broken

  run ndce --print-cache-path
  [ "$status" -eq 0 ]
  cache_dir=$(dirname -- "$output")

  run --separate-stderr ndce
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ -n "$stderr" ]

  shopt -s nullglob
  sh_entries=("$cache_dir"/*.sh)
  failed_entries=("$cache_dir"/*.failed)
  shopt -u nullglob
  [ "${#sh_entries[@]}" -eq 0 ]
  [ "${#failed_entries[@]}" -eq 1 ]
}

@test "broken after a good capture: stale fallback, negative cache, --refresh recaptures" {
  load_fixture flake-minimal
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  good_output=$output
  [ "$(nix_log_lines)" -eq 1 ]

  # BROKEN alone doesn't change the cache key, so it would never be noticed
  # while the old key is still a cache hit; pair it with a .nix edit so the
  # next call computes a new key, misses the cache, and actually attempts
  # (and fails) a capture.
  touch BROKEN
  echo "# now broken" >>flake.nix
  git add -- BROKEN flake.nix && git commit -q -m broken

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$output" = "$good_output" ]
  [ "$stderr" = "nix-devshell-cached-exports: devshell capture failed for $proj; using the last good environment. Fix it, then run: nix-devshell-cached-exports --refresh" ]
  [ "$(nix_log_lines)" -eq 2 ]

  # Negative cache: a 2nd broken call must not invoke the stub again.
  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ "$output" = "$good_output" ]
  [ "$(nix_log_lines)" -eq 2 ]

  # --refresh forces another capture attempt despite the failure marker.
  run --separate-stderr ndce --refresh
  [ "$status" -eq 0 ]
  [ "$output" = "$good_output" ]
  [ "$(nix_log_lines)" -eq 3 ]
}

@test "outside any project: exit 0, empty stdout and stderr, every mode" {
  outside=$BATS_TEST_TMPDIR/outside
  mkdir -p "$outside"
  cd "$outside"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]

  run --separate-stderr ndce --print-key
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]

  run --separate-stderr ndce --print-cache-path
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "--print-key is stable and changes after editing a .nix file; --print-cache-path is under XDG_CACHE_HOME" {
  load_fixture flake-minimal
  cd "$proj"

  run ndce --print-key
  [ "$status" -eq 0 ]
  key1=$output
  [ -n "$key1" ]

  run ndce --print-key
  [ "$status" -eq 0 ]
  [ "$output" = "$key1" ]

  run ndce --print-cache-path
  [ "$status" -eq 0 ]
  case "$output" in
    "$XDG_CACHE_HOME"/*) : ;;
    *)
      echo "cache path not under XDG_CACHE_HOME: $output" >&2
      return 1
      ;;
  esac

  echo "# a no-op comment" >>"$proj/flake.nix"
  git add -- flake.nix && git commit -q -m edit

  run ndce --print-key
  [ "$status" -eq 0 ]
  [ "$output" != "$key1" ]
}

@test "--format fish and an unknown flag both exit 2" {
  load_fixture flake-minimal
  cd "$proj"

  run --separate-stderr ndce --format fish
  [ "$status" -eq 2 ]
  [ -n "$stderr" ]

  run --separate-stderr ndce --bogus-flag
  [ "$status" -eq 2 ]
  [ -n "$stderr" ]
}

@test "concurrency: two simultaneous first loads produce exactly one capture" {
  load_fixture flake-minimal
  cd "$proj"
  export STUB_NIX_SLEEP=0.5

  ndce >"$BATS_TEST_TMPDIR/out1" 2>"$BATS_TEST_TMPDIR/err1" &
  pid1=$!
  ndce >"$BATS_TEST_TMPDIR/out2" 2>"$BATS_TEST_TMPDIR/err2" &
  pid2=$!

  wait "$pid1"
  status1=$?
  wait "$pid2"
  status2=$?

  [ "$status1" -eq 0 ]
  [ "$status2" -eq 0 ]
  diff "$BATS_TEST_TMPDIR/out1" "$BATS_TEST_TMPDIR/out2"
  [ "$(nix_log_lines)" -eq 1 ]
}

# Replaces the loaded fixture's stub-env.sh with $1 and commits it.
set_stub_env() {
  printf '%s\n' "$1" >"$proj/stub-env.sh"
  (cd "$proj" && git add -- stub-env.sh && git commit -q -m stub-env)
}

@test "a process the shell hook leaves running does not hold the capture lock" {
  load_fixture flake-minimal
  cd "$proj"
  set_stub_env 'sleep 30 </dev/null >/dev/null 2>&1 3>&- &
echo $! >"$PWD/bg.pid"
export FIXTURE_MINIMAL=1'

  run ndce
  [ "$status" -eq 0 ]

  echo "# edit" >>flake.nix
  git add -- flake.nix bg.pid && git commit -q -m edit

  run timeout 10 bash "$ndce_bin"
  kill "$(cat bg.pid)" 2>/dev/null || true
  [ "$status" -eq 0 ]
}

@test "entries the devshell repeats from the caller's PATH are not recorded as added" {
  load_fixture flake-minimal
  cd "$proj"
  set_stub_env 'export PATH="/opt/a/bin:/fake/keep:$PATH"'
  export PATH="$stubs:/fake/keep:$PATH"

  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [ "$__NDCE_ADDED_PATH" = "/opt/a/bin" ]

  # Loading a second project in the same shell keeps the caller's entry.
  load_fixture flake-path "$BATS_TEST_TMPDIR/other"
  cd "$proj"
  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [[ ":$PATH:" == *":/fake/keep:"* ]]
  [[ ":$PATH:" != *":/opt/a/bin:"* ]]
}

@test "text a shell hook prints to stdout does not corrupt the captured environment" {
  load_fixture flake-minimal
  cd "$proj"
  set_stub_env 'export AAA_FIRST=1 ZZZ_LAST=2
echo "GREETING=hello from the hook"
printf ready'

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [[ "$output" != *hello* ]]
  [[ "$output" != *ready* ]]
  eval "$output"
  [ "$AAA_FIRST" = 1 ]
  [ "$ZZZ_LAST" = 2 ]
}

@test "moving bytes across a file boundary changes the key" {
  load_fixture flake-minimal
  cd "$proj"
  keys=()
  for pair in $'x = 1;\n|y = 2;\n' $'x = 1;|\ny = 2;\n' $'x = 1;\ny| = 2;\n'; do
    printf '%s' "${pair%%|*}" >a.nix
    printf '%s' "${pair#*|}" >b.nix
    git add -- a.nix b.nix && git commit -q -m "$pair"
    run ndce --print-key
    [ "$status" -eq 0 ]
    keys+=("$output")
  done
  [ "${keys[0]}" != "${keys[1]}" ]
  [ "${keys[1]}" != "${keys[2]}" ]
  [ "${keys[0]}" != "${keys[2]}" ]
}

@test "a remembered failure prints one line, not the details again" {
  load_fixture flake-minimal
  cd "$proj"
  touch BROKEN
  git add -- BROKEN && git commit -q -m broken

  run --separate-stderr ndce
  [ "$status" -ne 0 ]

  run --separate-stderr ndce
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [[ "$stderr" == *--refresh* ]]
}

# Waits up to 10 s for the cache entry of the current key to appear.
wait_for_entry() {
  local path i
  path=$(ndce --print-cache-path)
  for i in $(seq 100); do
    [ -s "$path" ] && return 0
    sleep 0.1
  done
  return 1
}

@test "--max-wait, capture faster than the wait: prints the exports" {
  load_fixture flake-minimal
  cd "$proj"

  run --separate-stderr ndce --max-wait 10
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  eval "$output"
  [ "$FIXTURE_MINIMAL" = "1" ]
}

@test "--max-wait, slow first capture: returns early with nothing, capture finishes in the background" {
  load_fixture flake-minimal
  cd "$proj"
  export STUB_NIX_SLEEP=6

  start=$SECONDS
  run --separate-stderr ndce --max-wait 1
  [ $((SECONDS - start)) -lt 6 ]
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"still capturing"* ]]

  wait_for_entry
  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [ "$FIXTURE_MINIMAL" = "1" ]
  [ "$(nix_log_lines)" -eq 1 ]
}

@test "--max-wait, slow capture after an edit: prints the last good environment" {
  load_fixture flake-minimal
  cd "$proj"

  run ndce
  [ "$status" -eq 0 ]
  good_output=$output

  echo "# edit" >>flake.nix
  git add -- flake.nix && git commit -q -m edit
  export STUB_NIX_SLEEP=3

  run --separate-stderr ndce --max-wait 1
  [ "$status" -eq 0 ]
  [ "$output" = "$good_output" ]
  [[ "$stderr" == *"using the last good environment"* ]]

  wait_for_entry
  [ "$(nix_log_lines)" -eq 2 ]
}

@test "--max-wait: repeated calls during one capture start no second capture" {
  load_fixture flake-minimal
  cd "$proj"
  export STUB_NIX_SLEEP=2

  run ndce --max-wait 0
  [ "$status" -eq 0 ]
  run ndce --max-wait 0
  [ "$status" -eq 0 ]

  wait_for_entry
  [ "$(nix_log_lines)" -eq 1 ]
}

@test "--max-wait rejects a non-number and --refresh" {
  load_fixture flake-minimal
  cd "$proj"

  run --separate-stderr ndce --max-wait soon
  [ "$status" -eq 2 ]
  run --separate-stderr ndce --max-wait 5 --refresh
  [ "$status" -eq 2 ]
}

# ---------------------------------------------------------------------------
# Dependencies outside the .nix files

# Writes a git-initialised project at $proj whose flake.nix holds $1.
make_flake() {
  proj=$BATS_TEST_TMPDIR/proj
  mkdir -p "$proj"
  printf '%s\n' "$1" >"$proj/flake.nix"
  (cd "$proj" && git init -q -b main && git add -- flake.nix && git commit -q -m init)
  proj=$(cd -P "$proj" && pwd)
  cd "$proj"
}

key() {
  run ndce --print-key
  [ "$status" -eq 0 ]
  printf '%s' "$output"
}

@test "deps: a file a .nix file names by relative path joins the key" {
  make_flake '{ outputs = _: { x = builtins.readFile ./scripts/setup.sh; y = ../outside.txt; }; }'
  mkdir scripts
  echo one >scripts/setup.sh
  echo other >README.md
  k1=$(key)

  echo two >scripts/setup.sh
  k2=$(key)
  [ "$k2" != "$k1" ]

  echo changed >README.md
  [ "$(key)" = "$k2" ]

  # Paths are resolved from the .nix file's own directory.
  mkdir -p nix
  printf '{ a = import ../scripts/setup.sh; }\n' >nix/sub.nix
  git add -- scripts/setup.sh README.md nix/sub.nix && git commit -q -m sub
  k3=$(key)
  echo three >scripts/setup.sh
  [ "$(key)" != "$k3" ]
}

@test "deps: lock files join the key when named beside a .nix file or in a directory one names" {
  make_flake '{ outputs = _: { }; }'
  mkdir -p rust examples/web
  echo a >Cargo.lock
  echo a >rust/Cargo.lock
  echo a >examples/web/package-lock.json
  git add -- Cargo.lock rust/Cargo.lock examples/web/package-lock.json && git commit -q -m locks
  k1=$(key)

  # Not referenced: editing it does not change the key.
  echo b >Cargo.lock
  [ "$(key)" = "$k1" ]

  # Named in a .nix file: the one beside it counts, not a nested one.
  printf '{ outputs = _: { lock = "Cargo.lock"; }; }\n' >flake.nix
  git add -- flake.nix Cargo.lock && git commit -q -m named
  k2=$(key)
  echo b >rust/Cargo.lock
  [ "$(key)" = "$k2" ]
  echo c >Cargo.lock
  [ "$(key)" != "$k2" ]

  # In a directory a path literal names.
  printf '{ outputs = _: { lock = "${./rust}/x"; }; }\n' >flake.nix
  git add -- flake.nix Cargo.lock rust/Cargo.lock && git commit -q -m dir
  k3=$(key)
  echo c >rust/Cargo.lock
  [ "$(key)" != "$k3" ]

  # `src = ./.` counts the root's lock files, not nested ones.
  printf '{ outputs = _: { src = ./.; }; }\n' >flake.nix
  git add -- flake.nix rust/Cargo.lock && git commit -q -m src
  k4=$(key)
  echo b >examples/web/package-lock.json
  [ "$(key)" = "$k4" ]
  echo d >Cargo.lock
  [ "$(key)" != "$k4" ]
}

@test "deps: a deleted dependency changes the key" {
  make_flake '{ outputs = _: { x = builtins.readFile ./data.json; }; }'
  echo '{}' >data.json
  k1=$(key)
  rm data.json
  [ "$(key)" != "$k1" ]
}

@test "deps: a shell.nix project counts untracked .nix files; a flake does not" {
  load_fixture shell-nix
  cd "$proj"
  k1=$(key)
  echo '{ }' >extra.nix
  [ "$(key)" != "$k1" ]

  rm extra.nix
  make_flake '{ outputs = _: { }; }'
  k2=$(key)
  echo '{ }' >extra.nix
  [ "$(key)" = "$k2" ]
}

@test "deps: a shell.nix with <...> lookups keys on NIX_PATH; a flake does not" {
  load_fixture shell-nix
  cd "$proj"
  printf '{ pkgs ? import <nixpkgs> { } }: pkgs.mkShellNoCC { }\n' >shell.nix
  git add -- shell.nix && git commit -q -m angle
  k1=$(NIX_PATH=nixpkgs=/a key)
  [ "$(NIX_PATH=nixpkgs=/a key)" = "$k1" ]
  [ "$(NIX_PATH=nixpkgs=/b key)" != "$k1" ]

  make_flake '{ outputs = _: { x = <nixpkgs>; }; }'
  k2=$(NIX_PATH=nixpkgs=/a key)
  [ "$(NIX_PATH=nixpkgs=/b key)" = "$k2" ]
}

@test "deps: a project with none keeps its key, and records the scan once" {
  load_fixture flake-minimal
  cd "$proj"
  k1=$(key)
  run ndce --print-cache-path
  dir=${output%/*}
  # The key of a project without dependencies is the .nix files' own hash.
  [ -e "$dir/$k1.v3.deps" ]
  [ ! -s "$dir/$k1.v3.deps" ]
}

@test "a devshell launcher named after a command on PATH: warned at capture and once after" {
  load_fixture flake-minimal
  cd "$proj"
  dsd=$BATS_TEST_TMPDIR/devshell-dir
  mkdir -p "$dsd/bin" "$BATS_TEST_TMPDIR/real-bin"
  printf '#!/bin/sh\n' >"$dsd/entrypoint"
  chmod +x "$dsd/entrypoint"
  ln -s ../entrypoint "$dsd/bin/mycmd"
  printf '#!/bin/sh\n' >"$BATS_TEST_TMPDIR/real-bin/mycmd"
  chmod +x "$BATS_TEST_TMPDIR/real-bin/mycmd"
  set_stub_env "export DEVSHELL_DIR=$dsd
export FIXTURE_MINIMAL=1"
  export PATH="$BATS_TEST_TMPDIR/real-bin:$PATH"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [[ $stderr == *"launcher shadows $BATS_TEST_TMPDIR/real-bin/mycmd"* ]]

  run --separate-stderr ndce
  [[ $stderr == *"launcher shadows"* ]]

  run --separate-stderr ndce
  [ -z "$stderr" ]
  [[ $output == *FIXTURE_MINIMAL* ]]
}

@test "a devshell launcher with no command of its name on PATH: no warning" {
  load_fixture flake-minimal
  cd "$proj"
  dsd=$BATS_TEST_TMPDIR/devshell-dir
  mkdir -p "$dsd/bin"
  printf '#!/bin/sh\n' >"$dsd/entrypoint"
  ln -s ../entrypoint "$dsd/bin/ndce-test-no-such-command"
  set_stub_env "export DEVSHELL_DIR=$dsd"

  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "a capture prunes this project's cache files untouched for 30 days, and nothing else" {
  load_fixture flake-minimal
  cd "$proj"
  run ndce
  [ "$status" -eq 0 ]
  run ndce --print-cache-path
  cache_file=$output
  dir=${cache_file%/*}
  k=$(key)
  printf 'x' >"$dir/0123456789abcdef0123456789abcdef.sh"
  printf 'x' >"$dir/0123456789abcdef0123456789abcdef.failed"
  printf 'x' >"$dir/.$k.sh.AbCdEf"
  printf 'x' >"$dir/fedcba9876543210fedcba9876543210.sh"
  touch -d '40 days ago' "$dir/0123456789abcdef0123456789abcdef.sh" \
    "$dir/0123456789abcdef0123456789abcdef.failed" "$dir/.$k.sh.AbCdEf" \
    "$dir/$k.sh" "$dir/$k.v3.deps" "$dir/.lock"

  run ndce --refresh
  [ "$status" -eq 0 ]
  [ ! -e "$dir/0123456789abcdef0123456789abcdef.sh" ]
  [ ! -e "$dir/0123456789abcdef0123456789abcdef.failed" ]
  [ ! -e "$dir/.$k.sh.AbCdEf" ]
  [ -e "$dir/fedcba9876543210fedcba9876543210.sh" ]
  [ -e "$dir/$k.v3.deps" ]
  [ -e "$dir/.lock" ]
  [ -s "$cache_file" ]
  [ -L "$dir/last-good" ]
}

# prune_entry DIR KEY AGE : a cache entry as a flake capture leaves it: the
# exports, the deps record and the GC root (profile and generation links),
# all last written AGE ago (a `touch -d` date).
prune_entry() {
  mkdir -p "$1"
  printf 'x' >"$1/$2.sh"
  : >"$1/$2.v3.deps"
  ln -s "$BATS_TEST_TMPDIR/store/$2-env" "$1/$2.profile-1-link"
  ln -s "$2.profile-1-link" "$1/$2.profile"
  touch -h -d "$3" "$1/$2.sh" "$1/$2.v3.deps" "$1/$2.profile" "$1/$2.profile-1-link"
}

# Two project folders. In `a`: entries 40 days old (with a failure marker
# and a temp file), 30 days old (the one last-good names), 10 days old, and
# 2 days old (the newest), plus a fresh temp file; last-good and .lock are
# 40 days old. In `b`: entries 50 and 20 days old.
prune_cache() {
  a=$XDG_CACHE_HOME/nix-devshell-cached-exports/aaaaaaaaaaaaaaaa
  b=$XDG_CACHE_HOME/nix-devshell-cached-exports/bbbbbbbbbbbbbbbb
  old=11111111111111111111111111111111
  mid=22222222222222222222222222222222
  new=33333333333333333333333333333333
  good=44444444444444444444444444444444
  prune_entry "$a" "$old" '40 days ago'
  prune_entry "$a" "$good" '30 days ago'
  prune_entry "$a" "$mid" '10 days ago'
  prune_entry "$a" "$new" '2 days ago'
  printf 'x' >"$a/$old.failed"
  touch -d '40 days ago' "$a/$old.failed"
  ln -s "$good.sh" "$a/last-good"
  printf 'x' >"$a/.$old.sh.AbCdEf"
  printf 'x' >"$a/.$new.sh.GhIjKl"
  touch -h -d '40 days ago' "$a/last-good" "$a/.$old.sh.AbCdEf"
  : >"$a/.lock"
  touch -d '40 days ago' "$a/.lock"
  prune_entry "$b" "$old" '50 days ago'
  prune_entry "$b" "$mid" '20 days ago'
  : >"$b/.lock"
  touch -d '50 days ago' "$b/.lock"
}

@test "--prune: keeps each folder's newest entry, entries newer than --keep-days and last-good's; deletes the rest with their GC roots" {
  prune_cache
  run --separate-stderr ndce --prune --keep-days 7
  [ "$status" -eq 0 ]
  [[ $output == *"removed 3 entries and 3 GC roots (14 files, "*"B) in 2 of 2 project folders"* ]]

  # a: the old entry goes, with its root, record, failure marker and temp file.
  for f in "$old.sh" "$old.v3.deps" "$old.profile" "$old.profile-1-link" "$old.failed" ".$old.sh.AbCdEf"; do
    [ ! -e "$a/$f" ] && [ ! -L "$a/$f" ]
  done
  # The 10-day-old entry goes too: newer ones exist and it is past --keep-days.
  [ ! -e "$a/$mid.sh" ] && [ ! -L "$a/$mid.profile" ]
  # The 2-day-old one stays (newest, and within --keep-days); so does the one
  # last-good names, however old, and last-good, .lock and the fresh temp file.
  for f in "$new.sh" "$new.v3.deps" "$new.profile" "$new.profile-1-link" \
    "$good.sh" "$good.profile" "$good.profile-1-link" last-good .lock ".$new.sh.GhIjKl"; do
    [ -e "$a/$f" ] || [ -L "$a/$f" ]
  done
  # b: everything is old, so only its newest entry stays.
  [ ! -e "$b/$old.sh" ] && [ ! -L "$b/$old.profile" ] && [ ! -L "$b/$old.profile-1-link" ]
  [ -e "$b/$mid.sh" ] && [ -L "$b/$mid.profile" ] && [ -L "$b/$mid.profile-1-link" ]
  [ -e "$b/.lock" ]
}

@test "--prune --keep-days 0 keeps only the newest entry and last-good's; the default keeps 7 days" {
  prune_cache
  run ndce --prune
  [ "$status" -eq 0 ]
  [ -e "$a/$new.sh" ]
  run ndce --prune --keep-days=0
  [ "$status" -eq 0 ]
  [ -e "$a/$new.sh" ] && [ -e "$a/$good.sh" ] && [ -e "$b/$mid.sh" ]
  [ "$(find "$a" -name '*.sh' | wc -l)" -eq 2 ]
}

@test "--prune --dry-run lists what would go, by path, and deletes nothing" {
  prune_cache
  before=$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)
  run --separate-stderr ndce --prune --dry-run
  [ "$status" -eq 0 ]
  [ "$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)" = "$before" ]
  [[ $output == *"$a/$old.profile"$'\n'* ]]
  [[ $output == *"$b/$old.sh"$'\n'* ]]
  [[ $output != *"$new."* && $output != *"$good."* && $output != *last-good* && $output != *.lock* ]]
  [ "$(grep -c '^/' <<<"$output")" -eq 14 ]
  # The summary's size is the listed files' own sizes, symlinks not followed.
  bytes=0
  while IFS= read -r f; do
    bytes=$((bytes + $(find "$f" -maxdepth 0 -printf '%s')))
  done < <(grep '^/' <<<"$output")
  [[ ${lines[-1]} == *"would remove 3 entries and 3 GC roots (14 files, $(numfmt --to=iec-i --suffix=B "$bytes"))"* ]]
}

@test "--prune leaves a folder a capture has locked alone" {
  prune_cache
  exec 9>>"$b/.lock"
  flock 9
  run ndce --prune
  exec 9>&-
  [ "$status" -eq 0 ]
  [[ $output == *"in 1 of 2 project folders"*"skipped 1 folders it could not lock"* ]]
  [ -e "$b/$old.sh" ] && [ -L "$b/$old.profile" ]
  [ ! -e "$a/$old.sh" ]
}

@test "--prune with no cache, or with other modes' options, and those options without it" {
  run ndce --prune --dry-run
  [ "$status" -eq 0 ]
  [[ $output == *"0 of 0 project folders"* ]]
  run ndce --prune --refresh
  [ "$status" -eq 2 ]
  run ndce --prune --dir .
  [ "$status" -eq 2 ]
  run ndce --prune --keep-days 1x
  [ "$status" -eq 2 ]
  run ndce --dry-run
  [ "$status" -eq 2 ]
  run ndce --print-key --keep-days 3
  [ "$status" -eq 2 ]
}

# captured_root DIR : the flake-minimal fixture copied to DIR and captured;
# sets `proj` to its root, `folder` to its cache folder and `k` to its key,
# the same for every copy, since the key holds no path.
captured_root() {
  load_fixture flake-minimal "$1"
  cd "$proj"
  run ndce
  [ "$status" -eq 0 ]
  folder=$(dirname "$(ndce --print-cache-path)")
  k=$(key)
}

# live_and_gone : two captured roots, `live` and `gone`, with their folders
# `live_folder` and `gone_folder`; the root `gone` is then deleted.
live_and_gone() {
  captured_root "$BATS_TEST_TMPDIR/live"
  live=$proj live_folder=$folder
  captured_root "$BATS_TEST_TMPDIR/gone"
  gone=$proj gone_folder=$folder
  [ -L "$gone_folder/$k.profile" ]
  cd "$BATS_TEST_TMPDIR"
  rm -rf -- "$gone"
}

@test "a capture records the cache folder's project root" {
  captured_root "$BATS_TEST_TMPDIR/proj"
  [ "$(cat "$folder/root")" = "$proj" ]
  [ -z "$(find "$folder" -name '.root.*')" ]
}

@test "--prune deletes the whole folder of a project root that no longer exists, GC roots too, and keeps a live root's" {
  live_and_gone
  run --separate-stderr ndce --prune
  [ "$status" -eq 0 ]
  [ ! -e "$gone_folder" ]
  [ -e "$live_folder/$k.sh" ] && [ -L "$live_folder/$k.profile" ] && [ -L "$live_folder/last-good" ]
  [ "$(cat "$live_folder/root")" = "$live" ]
  [[ $output == *"removed 1 entries and 1 GC roots ("*") in 1 of 2 project folders: every file of the 1 folders whose project root no longer exists (1 entries, 1 GC roots), "* ]]
  [[ $output != *"no project root it can check"* ]]
}

@test "--prune --dry-run counts and lists a gone root's folder, and deletes nothing" {
  live_and_gone
  files=$(find "$gone_folder" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
  before=$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)
  run --separate-stderr ndce --prune --dry-run
  [ "$status" -eq 0 ]
  [ "$(find "$XDG_CACHE_HOME" | LC_ALL=C sort)" = "$before" ]
  [[ $output == *"$gone_folder/$k.profile"$'\n'* && $output == *"$gone_folder/root"$'\n'* ]]
  [[ $output != *"$live_folder"* ]]
  [ "$(grep -c '^/' <<<"$output")" -eq "$files" ]
  [[ ${lines[-1]} == *"would remove 1 entries and 1 GC roots ($files files, "*") in 1 of 2 project folders: every file of the 1 folders whose project root no longer exists (1 entries, 1 GC roots), "* ]]
}

@test "--prune finds a folder's root in its entries' headers when it has no record: gone, the folder goes; live, it gains its record" {
  live_and_gone
  rm -- "$live_folder/root" "$gone_folder/root"
  run --separate-stderr ndce --prune
  [ "$status" -eq 0 ]
  [ ! -e "$gone_folder" ]
  [ -e "$live_folder/$k.sh" ]
  [ "$(cat "$live_folder/root")" = "$live" ]
}

@test "--prune keeps a folder whose root it can't check, pruning it by age alone" {
  prune_cache
  # Neither names a root whose hash is its folder's name.
  printf '# nix-devshell-cached-exports v3 root=%s key=%s\n' "$BATS_TEST_TMPDIR/nowhere" "$new" >"$a/$new.sh"
  touch -d '2 days ago' "$a/$new.sh"
  printf '%s' "$BATS_TEST_TMPDIR/elsewhere" >"$b/root"
  run --separate-stderr ndce --prune --keep-days 7
  [ "$status" -eq 0 ]
  [ -e "$a/$new.sh" ] && [ -e "$a/$good.sh" ] && [ ! -e "$a/$old.sh" ]
  [ -e "$b/$mid.sh" ] && [ ! -e "$b/$old.sh" ] && [ -e "$b/root" ]
  [[ $output == *"removed 3 entries and 3 GC roots"*"every file of the 0 folders whose project root no longer exists (0 entries, 0 GC roots)"*"; 2 folders name no project root it can check, so only age prunes them" ]]
}

@test "--prune keeps the folder of a root it can't see for lack of permission" {
  [ "$(id -u)" -ne 0 ] || skip "root searches any directory"
  captured_root "$BATS_TEST_TMPDIR/shut/proj"
  cd "$BATS_TEST_TMPDIR"
  chmod u-x "$BATS_TEST_TMPDIR/shut"
  run --separate-stderr ndce --prune
  chmod u+x "$BATS_TEST_TMPDIR/shut"
  [ "$status" -eq 0 ]
  [ -e "$folder/$k.sh" ] && [ -L "$folder/$k.profile" ]
  [[ $output == *"; 1 folders name no project root it can check"* ]]
}

# A fake store, with one devshell path in it, for the PATH and GC tests.
fake_store() {
  export NIX_STORE_DIR=$BATS_TEST_TMPDIR/store
  tool=$NIX_STORE_DIR/aaaa-tool
  mkdir -p "$tool/bin"
}

@test "store entries the caller already has (inside the devshell) are still added; the placeholder is not" {
  load_fixture flake-minimal
  cd "$proj"
  fake_store
  set_stub_env "export PATH=\"$tool/bin:/path-not-set:\$PATH\""
  export PATH="$tool/bin:$PATH"

  run ndce
  [ "$status" -eq 0 ]
  [[ $output == *"__ndce_a='$tool/bin'"* ]]
  [[ $output != *path-not-set* ]]
}

@test "an entry whose devshell was garbage-collected is captured again" {
  load_fixture flake-minimal
  cd "$proj"
  fake_store
  set_stub_env "export PATH=\"$tool/bin:\$PATH\""

  run ndce
  [ "$status" -eq 0 ]
  [[ ${lines[0]} == *" store=$tool" ]]
  run ndce
  [ "$(nix_log_lines)" -eq 1 ]

  rm -rf "$tool"
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
}

@test "a broken flake does not fall back to a last good entry that was garbage-collected" {
  load_fixture flake-minimal
  cd "$proj"
  fake_store
  set_stub_env "export PATH=\"$tool/bin:\$PATH\""
  run ndce
  [ "$status" -eq 0 ]

  rm -rf "$tool"
  touch BROKEN
  echo "# edit" >>flake.nix
  git add -- BROKEN flake.nix && git commit -q -m broken
  run ndce
  [ "$status" -eq 1 ]
  [[ $output != *"export "* ]]
}

@test "by default every variable but SHELL is cached, in an owner-only directory" {
  load_fixture flake-minimal
  cd "$proj"
  set_stub_env 'export HF_TOKEN=tok-value SHELL=/bin/devshell-bash'
  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [[ $output == *"HF_TOKEN='tok-value'"* ]]
  [[ $output != *SHELL=* ]]
  [ -z "$stderr" ]
  run ndce --print-cache-path
  [ "$(stat -c %a "${output%/*}")" = 700 ]
}

@test "NDCE_SECRET_VARS keeps matching variables out of the cache, with a warning" {
  load_fixture flake-minimal
  cd "$proj"
  set_stub_env 'export HF_TOKEN=tok-value MY_Password=pw-value KEEP_ME=1'

  NDCE_SECRET_VARS='*TOKEN* *PASSWORD*' run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [[ $output == *"KEEP_ME"* ]]
  [[ $output != *tok-value* && $output != *pw-value* ]]
  [[ $stderr == *"left out of the cache by secret-vars (environment: NDCE_SECRET_VARS), so not set: HF_TOKEN MY_Password."* ]]
  run ndce --print-cache-path
  ! grep -q -e tok-value -e pw-value "$output"
}

# flake-minimal with a flake.lock, so that a capture may use a copy.
locked_flake() {
  load_fixture flake-minimal
  cd "$proj"
  echo '{}' >flake.lock
  git add -- flake.lock && git commit -q -m lock
}

@test "source: a flake that reads nothing else is captured from a copy of its files, with a GC root" {
  locked_flake
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  grep -q '^nix develop path:' "$STUB_NIX_LOG"
  k=$(key)
  run ndce --print-cache-path
  [ -L "${output%/*}/$k.profile" ]
  # The copy is gone once the capture is done.
  [ -z "$(find "${output%/*}" -name '.src.*')" ]
}

@test "source: a reference to the project's own source still tries the copy first" {
  locked_flake
  sed -i 's|FIXTURE_MINIMAL = "1";|FIXTURE_MINIMAL = "1"; src = inputs.self; other = ./.;|' flake.nix
  git add -- flake.nix && git commit -q -m self
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  grep -q '^nix develop path:' "$STUB_NIX_LOG"
}

@test "source: a devshell that depends on the copy is captured again from the project" {
  locked_flake
  touch REFS_SOURCE
  git add -- REFS_SOURCE && git commit -q -m refs
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  grep -q '^nix develop path:' "$STUB_NIX_LOG"
  grep -q "^nix develop $proj " "$STUB_NIX_LOG"
}

@test "source: a path reaching outside the project, or NDCE_FLAKE_SOURCE=tree, uses the project" {
  locked_flake
  mkdir -p ../sibling
  sed -i 's|FIXTURE_MINIMAL = "1";|FIXTURE_MINIMAL = "1"; other = ../sibling;|' flake.nix
  git add -- flake.nix && git commit -q -m outside
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  grep -q "^nix develop $proj " "$STUB_NIX_LOG"

  sed -i 's|other = ../sibling;||' flake.nix
  git add -- flake.nix && git commit -q -m plain
  : >"$STUB_NIX_LOG"
  NDCE_FLAKE_SOURCE=tree run ndce
  [ "$status" -eq 0 ]
  grep -q "^nix develop $proj " "$STUB_NIX_LOG"

  NDCE_FLAKE_SOURCE=bogus run ndce
  [ "$status" -eq 1 ]
}

@test "source: NDCE_FLAKE_SOURCE=minimal keeps the copy without checking it" {
  locked_flake
  touch REFS_SOURCE
  git add -- REFS_SOURCE && git commit -q -m refs
  NDCE_FLAKE_SOURCE=minimal run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 1 ]
  grep -q '^nix develop path:' "$STUB_NIX_LOG"
}

# Two projects with different devshells, loaded one after the other.
two_projects() {
  load_fixture flake-minimal "$BATS_TEST_TMPDIR/a"
  a=$proj
  set_stub_env 'export ONLY_A=1 SHARED=a PATH="/opt/a/bin:$PATH"'
  load_fixture flake-minimal "$BATS_TEST_TMPDIR/b"
  b=$proj
  set_stub_env 'export SHARED=b'
}

@test "unload: loading another project takes the first one's variables and PATH entries out" {
  two_projects
  export SHARED=caller
  cd "$a"
  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [ "$ONLY_A" = 1 ] && [ "$SHARED" = a ]
  [[ ":$PATH:" == *":/opt/a/bin:"* ]]

  cd "$b"
  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [ -z "${ONLY_A+set}" ]
  [ "$SHARED" = b ]
  [[ ":$PATH:" != *":/opt/a/bin:"* ]]
  [ "$__NDCE_ROOT" = "$b" ]
}

@test "unload: a project that cannot load yet, or no project, leaves none of the last one's environment" {
  two_projects
  cd "$a"
  run ndce
  eval "$output"
  [ "$ONLY_A" = 1 ]
  path_before_a=${PATH#/opt/a/bin:}

  # b is still capturing: nothing of a's may remain.
  cd "$b"
  STUB_NIX_SLEEP=3 run --separate-stderr ndce --max-wait 1
  [ "$status" -eq 0 ]
  [[ $stderr == *"still capturing"* ]]
  eval "$output"
  [ -z "${ONLY_A+set}" ] && [ -z "${IN_NIX_SHELL+set}" ] && [ -z "${__NDCE_ROOT+set}" ]
  [ "$PATH" = "$path_before_a" ]

  # Outside any project, the same.
  cd "$a"
  run ndce
  eval "$output"
  [ "$ONLY_A" = 1 ]
  cd "$BATS_TEST_TMPDIR"
  run ndce
  [ "$status" -eq 0 ]
  eval "$output"
  [ -z "${ONLY_A+set}" ] && [ "$PATH" = "$path_before_a" ]

  # The other modes print only what they are asked for.
  cd "$a"
  run ndce
  eval "$output"
  cd "$BATS_TEST_TMPDIR"
  run --separate-stderr ndce --print-key
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "unload: the same project loaded twice keeps its variables" {
  two_projects
  cd "$a"
  run ndce
  eval "$output"
  run ndce
  eval "$output"
  [ "$ONLY_A" = 1 ]
}

@test "source: a copy that fails to evaluate is retried on the project" {
  locked_flake
  touch NEEDS_TREE
  git add -- NEEDS_TREE && git commit -q -m needs-tree
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
  grep -q '^nix develop path:' "$STUB_NIX_LOG"
  grep -q "^nix develop $proj " "$STUB_NIX_LOG"
}

@test "lock: a capture from the copy leaves the project's flake.lock alone" {
  locked_flake
  touch LOCK_UPDATE
  git add -- LOCK_UPDATE && git commit -q -m lock-update
  run ndce
  [ "$status" -eq 0 ]
  [ "$(cat flake.lock)" = '{}' ]
  grep -q '^nix develop path:[^ ]* --no-write-lock-file ' "$STUB_NIX_LOG"
  # The lock file is unchanged, so the next call is a hit.
  run ndce
  [ "$(nix_log_lines)" -eq 1 ]
}

@test "lock: a capture of a flake without a flake.lock does not create one" {
  load_fixture flake-minimal
  cd "$proj"
  touch LOCK_UPDATE
  git add -- LOCK_UPDATE && git commit -q -m lock-update
  run ndce
  [ "$status" -eq 0 ]
  [ ! -e flake.lock ]
  grep -q "^nix develop $proj --no-write-lock-file " "$STUB_NIX_LOG"
  run ndce
  [ "$(nix_log_lines)" -eq 1 ]
}

@test "lock: a flake.lock written while a capture runs is kept, and captured again" {
  locked_flake
  export STUB_NIX_SLEEP=1
  ndce >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err" &
  pid=$!
  for _ in $(seq 100); do
    [ "$(nix_log_lines)" -ge 1 ] && break
    sleep 0.1
  done
  [ "$(nix_log_lines)" -ge 1 ]
  echo '{"updated by the user": true}' >flake.lock
  wait "$pid"
  [ "$(cat flake.lock)" = '{"updated by the user": true}' ]
  # The capture used the old lock file, so it is not stored under the new
  # one's key: the next call captures again.
  unset STUB_NIX_SLEEP
  run ndce
  [ "$status" -eq 0 ]
  [ "$(nix_log_lines)" -eq 2 ]
}

# ---------------------------------------------------------------------------
# Settings

defaults_toml() {
  cat "$repo/share/nix-devshell-cached-exports/defaults.toml"
}

write_user_config() {
  mkdir -p "${user_config%/*}"
  printf '%s\n' "$@" >"$user_config"
}

@test "config: the defaults file names every setting the command reads, each with a comment" {
  known=$(sed -n 's/^readonly SETTINGS=(\(.*\))$/\1/p' "$ndce_bin")
  [ -n "$known" ]
  in_file=$(defaults_toml | sed -n 's/^\([a-z-]*\) = .*/\1/p')
  [ "$(tr ' ' '\n' <<<"$known" | sort)" = "$(sort <<<"$in_file")" ]
  # Each setting's line follows a comment.
  run awk '/^[a-z-]+ = / && prev !~ /^#/ { print; bad = 1 } { prev = $0 } END { exit bad }' \
    "$repo/share/nix-devshell-cached-exports/defaults.toml"
  [ "$status" -eq 0 ]
  run ndce --print-defaults
  [ "$status" -eq 0 ]
  [ "$output" = "$(defaults_toml)" ]
}

@test "config: no user config, or an empty one, gives exactly the defaults" {
  unset NDCE_PASSTHROUGH
  run --separate-stderr ndce --print-config
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  none=$output
  [ "$(grep -c '  # defaults: ' <<<"$none")" -eq 5 ]
  [[ $none == *'flake-source = "auto"'* ]]
  [[ $none == *'secret-vars = []'* ]]
  [[ $none == *'prepend-vars = ["PATH", "XDG_DATA_DIRS"]'* ]]
  [[ $none == *'passthrough = ["HOME", "USER", '*'"XDG_*", "TMPDIR"]'* ]]

  write_user_config ''
  run --separate-stderr ndce --print-config
  [ "$status" -eq 0 ]
  [ "$output" = "$none" ]
}

@test "config: a user file changes only its keys; a list replaces whole; the environment wins" {
  unset NDCE_PASSTHROUGH
  write_user_config '# mine' \
    'secret-vars = [' \
    "  \"*TOKEN*\", # API tokens" \
    "  '*KEY*'" \
    ']' \
    'prepend-vars = []' \
    "flake-source = 'tree'"
  run --separate-stderr ndce --print-config
  [ "$status" -eq 0 ]
  [[ $output == *"secret-vars = [\"*TOKEN*\", \"*KEY*\"]  # user: $user_config"* ]]
  [[ $output == *"prepend-vars = []  # user: $user_config"* ]]
  [[ $output == *"flake-source = \"tree\"  # user: $user_config"* ]]
  [[ $output == *'exclude = ["TMPDIR", '*'  # defaults: '* ]]

  NDCE_FLAKE_SOURCE=minimal NDCE_SECRET_VARS='A  B' run ndce --print-config
  [[ $output == *'flake-source = "minimal"  # environment: NDCE_FLAKE_SOURCE'* ]]
  [[ $output == *'secret-vars = ["A", "B"]  # environment: NDCE_SECRET_VARS'* ]]
}

@test "config: a list's comma may start the next line" {
  write_user_config 'exclude = ["A"' '  , "B"' '  ,]'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 0 ]
  [[ $output == *"exclude = [\"A\", \"B\"]  # user: $user_config"* ]]
}

@test "config: an unknown key, a wrong kind or value, or a key set twice is refused" {
  write_user_config 'flake_sourc = "tree"'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [ "$stderr" = "nix-devshell-cached-exports: $user_config:1: unknown setting: flake_sourc (did you mean flake-source?)" ]

  write_user_config '' 'colour = "red"'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [[ $stderr == *"$user_config:2: unknown setting: colour" ]]

  write_user_config 'exclude = "SHELL"'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [[ $stderr == *"exclude takes a list"* ]]

  write_user_config 'flake-source = "nope"'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [[ $stderr == *"flake-source must be auto, minimal or tree: nope" ]]

  write_user_config 'exclude = ["A" "B"]'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [[ $stderr == *"expected , or ] in exclude" ]]

  write_user_config 'exclude = ["A",' '"B"'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [[ $stderr == *"the list has no closing ]" ]]

  write_user_config 'exclude = []' 'exclude = ["A"]'
  run --separate-stderr ndce --print-config
  [ "$status" -eq 1 ]
  [[ $stderr == *"$user_config:2: exclude is set twice" ]]

  # A broken user file stops a load too, rather than being ignored.
  load_fixture flake-minimal
  cd "$proj"
  write_user_config 'colour = "red"'
  run ndce
  [ "$status" -eq 1 ]
  [ "$(nix_log_lines)" -eq 0 ]
}

@test "config: the user file's settings reach the capture" {
  load_fixture flake-minimal
  cd "$proj"
  set_stub_env 'export HF_TOKEN=tok-value KEEP_ME=1'
  write_user_config 'secret-vars = ["*token*"]'
  run --separate-stderr ndce
  [ "$status" -eq 0 ]
  [[ $output == *KEEP_ME* && $output != *tok-value* ]]
  [[ $stderr == *"HF_TOKEN"* ]]
}

@test "config: --print-config and --print-defaults take no project options" {
  run ndce --print-config --dir .
  [ "$status" -eq 2 ]
  run ndce --print-defaults --refresh
  [ "$status" -eq 2 ]
  run ndce --print-config --print-key
  [ "$status" -eq 2 ]
}

@test "--shell-hook loads exports and cd switches between projects in bash and zsh" {
  load_fixture flake-minimal "$BATS_TEST_TMPDIR/proj-a"
  proj_a=$proj
  load_fixture shell-nix "$BATS_TEST_TMPDIR/proj-b"
  proj_b=$proj
  outside=$BATS_TEST_TMPDIR/outside
  mkdir -p "$outside"

  # Pre-capture both projects so the hook reads from cache.
  run ndce --dir "$proj_a"
  [ "$status" -eq 0 ]
  run ndce --dir "$proj_b"
  [ "$status" -eq 0 ]

  local sh
  for sh in /bin/bash bash zsh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    run env PATH="$repo/bin:$PATH" "$sh" -c '
      cd "$1"
      eval "$(nix-devshell-cached-exports --shell-hook </dev/null)"
      a="${FIXTURE_MINIMAL-}:${FIXTURE_SHELL_NIX-}"
      cd "$2"
      b="${FIXTURE_MINIMAL-}:${FIXTURE_SHELL_NIX-}"
      cd "$3"
      c="${FIXTURE_MINIMAL-}:${FIXTURE_SHELL_NIX-}"
      printf "%s|%s|%s\n" "$a" "$b" "$c"
    ' _ "$proj_a" "$proj_b" "$outside"
    [ "$status" -eq 0 ] || { echo "sh=$sh status=$status output=$output"; return 1; }
    [ "$output" = "1:|:1|:" ] || { echo "sh=$sh output=$output"; return 1; }
  done
}

@test "--exec exits 2 when program is missing or combined with project options" {
  run ndce --exec
  [ "$status" -eq 2 ]
  run ndce --exec --
  [ "$status" -eq 2 ]
  run ndce --exec ""
  [ "$status" -eq 2 ]
  run ndce --dir . --exec true
  [ "$status" -eq 2 ]
  run ndce --shell-hook --dir .
  [ "$status" -eq 2 ]
}

@test "--exec with non-interactive zsh loads devshell, reloads on cd, and cleans internal vars" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  load_fixture flake-minimal "$BATS_TEST_TMPDIR/proj-a"
  proj_a=$proj
  load_fixture shell-nix "$BATS_TEST_TMPDIR/proj-b"
  proj_b=$proj
  run ndce --dir "$proj_a"
  [ "$status" -eq 0 ]
  run ndce --dir "$proj_b"
  [ "$status" -eq 0 ]

  cd "$proj_a"
  marker_bin=$BATS_TEST_TMPDIR/caller-marker-bin
  mkdir -p "$marker_bin"
  run env -u ZDOTDIR -u BASH_ENV PATH="$repo/bin:$marker_bin:$PATH" "$ndce_bin" --exec zsh -c '
    a="${FIXTURE_MINIMAL-}:${FIXTURE_SHELL_NIX-}"
    cd "$1"
    b="${FIXTURE_MINIMAL-}:${FIXTURE_SHELL_NIX-}"
    printf "%s|%s|z=%s|oz=%s|ozs=%s|has_marker=%s\n" \
      "$a" "$b" \
      "${ZDOTDIR-UNSET}" "${__NDCE_ORIG_ZDOTDIR-UNSET}" "${__NDCE_ORIG_ZDOTDIR_SET-UNSET}" \
      "$(case ":$PATH:" in *":$2:"*) echo yes ;; *) echo no ;; esac)"
  ' _ "$proj_b" "$marker_bin"
  [ "$status" -eq 0 ] || { echo "status=$status output=$output"; return 1; }
  [ "$output" = "1:|:1|z=UNSET|oz=UNSET|ozs=UNSET|has_marker=yes" ] || { echo "output=$output"; return 1; }
}

@test "--exec with interactive zsh does not load devshell or define cd, and preserves custom ZDOTDIR" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  load_fixture flake-minimal
  run ndce --dir "$proj"
  [ "$status" -eq 0 ]

  custom_zdotdir=$BATS_TEST_TMPDIR/custom-zdotdir
  mkdir -p "$custom_zdotdir"
  cat >"$HOME/.zshenv" <<EOF
export ZDOTDIR="$custom_zdotdir"
export USER_ZSHENV_RAN=1
EOF

  cd "$proj"
  run env -u ZDOTDIR -u BASH_ENV PATH="$repo/bin:$PATH" "$ndce_bin" --exec zsh -i -c '
    printf "min=%s|user=%s|z=%s|cd=%s\n" \
      "${FIXTURE_MINIMAL-UNSET}" "${USER_ZSHENV_RAN-UNSET}" "${ZDOTDIR-UNSET}" \
      "$(whence -w cd)"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "min=UNSET|user=1|z=$custom_zdotdir|cd=cd: builtin" ]
}

@test "--exec with non-interactive bash loads devshell, chains preexisting BASH_ENV, and cleans internal vars" {
  load_fixture flake-minimal
  run ndce --dir "$proj"
  [ "$status" -eq 0 ]

  orig_bash_env=$BATS_TEST_TMPDIR/orig-bash-env.sh
  cat >"$orig_bash_env" <<'EOF'
export ORIG_BASH_ENV_RAN=yes
EOF

  cd "$proj"
  run env -u ZDOTDIR BASH_ENV="$orig_bash_env" PATH="$repo/bin:$PATH" "$ndce_bin" --exec bash -c '
    printf "min=%s|orig=%s|be=%s|obe=%s|obes=%s\n" \
      "${FIXTURE_MINIMAL-UNSET}" "${ORIG_BASH_ENV_RAN-UNSET}" \
      "${BASH_ENV-UNSET}" "${__NDCE_ORIG_BASH_ENV-UNSET}" "${__NDCE_ORIG_BASH_ENV_SET-UNSET}"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "min=1|orig=yes|be=$orig_bash_env|obe=UNSET|obes=UNSET" ]
}
