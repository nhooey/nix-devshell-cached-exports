#!/usr/bin/env bats
# Cache key calculation, file boundary sensitivity, and external dependency tracking.

bats_require_minimum_version 1.5.0

load ../helpers/unit

setup() {
  unit_setup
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
