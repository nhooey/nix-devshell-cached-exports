#!/usr/bin/env bats
# Shipped defaults, user config.toml parsing, precedence, and validation.

bats_require_minimum_version 1.5.0

load ../helpers/unit

setup() {
  unit_setup
}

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
