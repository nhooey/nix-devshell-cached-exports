#!/usr/bin/env bash
# SubagentStart hook: tells each subagent started in a Nix project that its
# Bash commands already load the devshell, so it runs tools directly instead
# of paying seconds per call for `nix develop --command`, and how a command
# gets another checkout's environment. Says nothing outside a Nix project or
# without the command installed.
set -euo pipefail

# shellcheck source=/dev/null
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

ndce_installed || exit 0

input=$(cat)
dir=$(ndce_extract_cwd "$input")
ndce_in_nix_project "$dir" || exit 0

# Plain text without quotes or backslashes, so it goes into the JSON as is.
context=$(ndce_subagent_context)
printf '{"hookSpecificOutput":{"hookEventName":"SubagentStart","additionalContext":"%s"}}\n' "$context"
