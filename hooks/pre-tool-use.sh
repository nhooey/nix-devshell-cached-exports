#!/usr/bin/env bash
# PreToolUse hook for Bash: when a command runs something through
# `nix develop --command` (or `nix-shell --run`) on the current directory's
# devshell, which the plugin already loads, reminds Claude that it costs
# seconds per call and is not needed. A reminder only: the command still
# runs, since another flake or devshell output can be a good reason.
set -euo pipefail

# shellcheck source=/dev/null
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

ndce_installed || exit 0

# The command, as JSON text: matching the raw input avoids needing jq, and
# these words come through JSON encoding unchanged.
input=$(cat)
grep -qE 'nix develop( +(\.|path:\.))? +(-c|--command) |nix-shell( +(shell|default)\.nix)? +--(run|command) ' \
  <<<"$input" || exit 0

dir=$(ndce_extract_cwd "$input")
ndce_in_nix_project "$dir" || exit 0

# Plain text without quotes or backslashes, so it goes into the JSON as is.
context=$(ndce_pre_tool_use_context)
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"%s"}}\n' "$context"
