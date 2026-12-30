---
state: proposed
touches:
  - bin/nix-devshell-cached-exports
  - share/nix-devshell-cached-exports/bash-env.sh
  - share/nix-devshell-cached-exports/zdotdir/.zshenv
  - plugins/antigravity/plugin.json
  - plugins/antigravity/hooks.json
  - plugins/antigravity/session-start.sh
observed-commit: 1fdb393
---

# Generate plugins from adapters and use native session environment hooks

## Observed state

`plugins/antigravity/` ships a hand-written Antigravity `SessionStart` plugin beside `.claude-plugin/` and `hooks/`, sharing helper functions in `hooks/common.sh`.
`nix-devshell-cached-exports --exec` wraps launched programs with custom `ZDOTDIR` (`share/nix-devshell-cached-exports/zdotdir/.zshenv`) and `BASH_ENV` (`share/nix-devshell-cached-exports/bash-env.sh`) files because Antigravity has no native equivalent to `CLAUDE_ENV_FILE`.

## Desired state

- Both the Claude Code plugin and the Antigravity plugin are generated from one shared plugin definition via `agent-plugin-adapters`, and the hand-written `plugins/antigravity/` tree is removed.
- Antigravity loads `--shell-hook` directly through a native session environment-file hook, `--exec` and its `ZDOTDIR`/`BASH_ENV` wrapper files are removed, and no comment in the repository names `native-cross-harness-plugins`.

### Check

- `nix flake check` passes all plugin packaging and shell-hook tests after removing `plugins/antigravity/` and the `ZDOTDIR`/`BASH_ENV` wrapper scripts.
- `grep -rn native-cross-harness-plugins bin/ plugins/ share/` returns no matches.

## Transition

1. Confirm upstream Antigravity supports a native session environment-file hook that propagates exports into child shells.
2. Replace the hand-written `plugins/antigravity/` files with shared `agent-plugin-adapters` generation in `flake.nix`.
3. Remove `--exec`, `share/nix-devshell-cached-exports/bash-env.sh`, `share/nix-devshell-cached-exports/zdotdir/.zshenv`, and the compromise comments pointing at this node.
