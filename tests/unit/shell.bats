#!/usr/bin/env bats
# Project unloading, --shell-hook cd switching, and --exec bash/zsh wrappers.

bats_require_minimum_version 1.5.0

load ../helpers/unit

setup() {
  unit_setup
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
