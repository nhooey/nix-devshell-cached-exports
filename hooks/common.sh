# Shared helpers and guidance messages for Claude Code and Antigravity hooks.

ndce_installed() {
  command -v nix-devshell-cached-exports >/dev/null 2>&1
}

ndce_missing_message() {
  printf '%s\n' "nix-devshell-cached-exports: not found on PATH; install it with: nix profile install github:nhooey/nix-devshell-cached-exports"
}

# Extracts the "cwd" string from a hook JSON payload without requiring jq
# (a path with a quote or backslash falls back to empty, i.e. the hook's cwd).
ndce_extract_cwd() {
  grep -oE '"cwd": *"[^"\\]*"' <<<"$1" | head -n 1 | sed -E 's/^"cwd": *"//; s/"$//' || true
}

ndce_in_nix_project() {
  local dir=${1-} key
  if [[ -n $dir ]]; then
    key=$(nix-devshell-cached-exports --print-key --dir "$dir" </dev/null 2>/dev/null) || return 1
  else
    key=$(nix-devshell-cached-exports --print-key </dev/null 2>/dev/null) || return 1
  fi
  [[ -n $key ]]
}

ndce_warm_cache() {
  local dir=${1-}
  if [[ -n $dir ]]; then
    (nix-devshell-cached-exports --dir "$dir" </dev/null >/dev/null 2>&1 &)
  else
    (nix-devshell-cached-exports </dev/null >/dev/null 2>&1 &)
  fi
}

ndce_subagent_context() {
  printf '%s' "Every Bash command you run already has this project's Nix devshell loaded \
(by the nix-devshell-cached-exports plugin), for the directory the command starts in. \
Run the devshell's tools directly: wrapping them in nix develop --command costs seconds \
per call and gains nothing, since a change to the .nix files is picked up on the next \
command. A cd at the top level of a Bash command loads the new directory's devshell; \
a cd inside bash -c or a script does not, and the tools keep running from the previous \
checkout. To work in another checkout or worktree, cd there at the top level."
}

ndce_pre_tool_use_context() {
  printf '%s' "This Bash command already starts with this directory's Nix devshell loaded \
(the nix-devshell-cached-exports plugin), so nix develop --command or nix-shell --run \
only adds seconds per call. Run the tool directly next time, unless you need a \
different flake or devshell output."
}

ndce_antigravity_session_context() {
  printf '%s' "Non-interactive shell commands in this session (when started under \
nix-devshell-cached-exports --exec) already have this project's Nix devshell loaded \
for the directory the command starts in. Run the devshell's tools directly: wrapping \
them in nix develop --command costs seconds per call and gains nothing, since a change \
to the .nix files is picked up on the next command. A cd at the top level of a command \
reloads the new directory's devshell; a cd inside a child script does not."
}
