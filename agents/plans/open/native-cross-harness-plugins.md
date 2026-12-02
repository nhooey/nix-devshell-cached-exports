---
title: Generate plugins from adapters and use native session environment hooks
state: proposed
kind: implementation
touches:
  - bin/nix-devshell-cached-exports
  - share/nix-devshell-cached-exports/bash-env.sh
  - share/nix-devshell-cached-exports/zdotdir/.zshenv
  - plugins/antigravity/plugin.json
  - plugins/antigravity/hooks.json
  - plugins/antigravity/session-start.sh
---

# Generate plugins from adapters and use native session environment hooks

## The ideal

Both the Claude Code plugin and the Antigravity plugin are generated from one
shared plugin definition via `agent-plugin-adapters`, rather than maintained as
two hand-written plugin trees.
Antigravity loads cached devshell exports through a native session
environment-file hook (analogous to Claude Code's `CLAUDE_ENV_FILE`), so
`nix-devshell-cached-exports` does not need a `--exec` launcher wrapping
`ZDOTDIR` and `BASH_ENV`.

## Done instead

- `plugins/antigravity/` ships a hand-written Antigravity `SessionStart` plugin
  beside `.claude-plugin/` and `hooks/`, sharing helper functions in
  `hooks/common.sh`.
- `nix-devshell-cached-exports --exec` wraps a launched program with custom
  `ZDOTDIR` (`share/nix-devshell-cached-exports/zdotdir/.zshenv`) and
  `BASH_ENV` (`share/nix-devshell-cached-exports/bash-env.sh`) files so
  non-interactive zsh and bash child shells evaluate `--shell-hook`
  automatically.

## Done when

- Both harness plugins are built from `agent-plugin-adapters` and the
  hand-written `plugins/antigravity/` tree is removed.
- Antigravity's native session environment-file hook loads `--shell-hook`
  directly, `--exec` and its `ZDOTDIR`/`BASH_ENV` wrapper files are removed (or
  retired), and no comment in the repository names this node.
