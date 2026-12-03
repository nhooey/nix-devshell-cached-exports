#!/usr/bin/env bash
# Compromise: plan node native-cross-harness-plugins
# Antigravity SessionStart hook: warms the nix-devshell-cached-exports cache in
# the background and, in a Nix project, injects a system message stating that
# non-interactive shell commands already have the project's devshell loaded.
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ -f $script_dir/common.sh ]]; then
  # shellcheck source=/dev/null
  source "$script_dir/common.sh"
else
  # shellcheck source=/dev/null
  source "$script_dir/../../hooks/common.sh"
fi

ndce_installed || exit 0

input=$(cat)
dir=$(ndce_extract_cwd "$input")
ndce_in_nix_project "$dir" || exit 0

ndce_warm_cache "$dir"

msg=$(ndce_antigravity_session_context)
jq --null-input --arg msg "$msg" '{injectSteps: [{systemMessage: {systemMessage: $msg}}]}'
