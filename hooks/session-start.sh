#!/usr/bin/env bash
# SessionStart hook: makes the current project's cached devshell exports
# available to every Bash tool command in the session, by appending to
# $CLAUDE_ENV_FILE (Claude Code prepends that file's contents to each Bash
# command it runs). Refers to the command by name only: no store paths, no
# vendored copy, no `nix run`.
set -euo pipefail

# shellcheck source=/dev/null
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

if ! ndce_installed; then
  ndce_missing_message >&2
  exit 0
fi

if [ -z "${CLAUDE_ENV_FILE:-}" ]; then
  exit 0
fi

# The plugin and the command are installed separately, so the command may
# predate --shell-hook or --max-wait. Use --shell-hook when supported; fall
# back to the two-line snippet for older installed binaries.
help_text=$(nix-devshell-cached-exports --help 2>/dev/null || true)
lines=()
if grep -qF -- --shell-hook <<<"$help_text"; then
  # shellcheck disable=SC2016 # literal text to write to CLAUDE_ENV_FILE, not an expansion here
  lines+=('command -v nix-devshell-cached-exports >/dev/null 2>&1 && eval "$(nix-devshell-cached-exports --shell-hook </dev/null)"')
else
  MAX_WAIT=10
  args=
  if grep -qF -- --max-wait <<<"$help_text"; then
    args=" --max-wait $MAX_WAIT"
  fi
  # shellcheck disable=SC2016 # literal text to write to CLAUDE_ENV_FILE, not an expansion here
  load='eval "$(nix-devshell-cached-exports'"$args"' </dev/null)"'
  # shellcheck disable=SC2016 # literal text to write to CLAUDE_ENV_FILE, not an expansion here
  lines+=('command -v nix-devshell-cached-exports >/dev/null 2>&1 && '"$load")
  # shellcheck disable=SC2016 # literal text to write to CLAUDE_ENV_FILE, not an expansion here
  lines+=('cd() { builtin cd "$@" || return; command -v nix-devshell-cached-exports >/dev/null 2>&1 && '"$load"'; return 0; }')
fi

for l in "${lines[@]}"; do
  if [ ! -f "$CLAUDE_ENV_FILE" ] || ! grep -qF -- "$l" "$CLAUDE_ENV_FILE"; then
    printf '%s\n' "$l" >>"$CLAUDE_ENV_FILE"
  fi
done

# Warm the cache in the background: a first capture takes seconds, and
# session start should not wait for it. The command's lock makes the first
# Bash command wait for this capture instead of starting a second one.
ndce_warm_cache
