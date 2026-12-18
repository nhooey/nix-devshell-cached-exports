#!/usr/bin/env bats
# Git worktree isolation, sibling seeding, and git-worktree-manager build-variable handoff.

bats_require_minimum_version 1.5.0

load ../helpers/unit

setup() {
  unit_setup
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
