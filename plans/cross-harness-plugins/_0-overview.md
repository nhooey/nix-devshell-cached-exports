---
state: proposed
needs:
  - native-cross-harness-plugins
---

# Cross-harness plugins

Unify Claude Code and Antigravity plugin generation through `agent-plugin-adapters` and drop `ZDOTDIR`/`BASH_ENV` wrapper shims once Antigravity supports native session environment-file hooks.

| Before | After |
| --- | --- |
| Hand-written `plugins/antigravity/` tree maintained beside `.claude-plugin/` and `hooks/` | Both Claude Code and Antigravity plugins generated from one `agent-plugin-adapters` definition |
| `--exec` wraps launched shells with custom `ZDOTDIR` and `BASH_ENV` scripts | Antigravity loads `--shell-hook` via a native session environment-file hook |

**Scope:** Architecture / packaging · Targets `bin/nix-devshell-cached-exports`, `share/nix-devshell-cached-exports/`, and `plugins/` · Blocked until upstream Antigravity ships a native session environment-file hook.

## Desired state

- Both Claude Code and Antigravity plugins are generated from one shared `agent-plugin-adapters` definition with no hand-written `plugins/antigravity/` tree.
- Antigravity loads cached devshell exports through a native session environment-file hook, retiring `--exec` and its `ZDOTDIR`/`BASH_ENV` wrapper files.

### Check

- `nix flake check` builds and verifies both generated harness plugins with no hand-written `plugins/antigravity/` files left in the repository.
- No comment in the repository references `native-cross-harness-plugins`.

## Scope boundaries

### Non-Goals

- Changing cached export capture or invalidation formats in `bin/nix-devshell-cached-exports`.

### Rabbit Holes

- Do not retire `--exec` before verifying that Antigravity's native session environment-file hook propagates devshell `PATH` and environment exports to non-interactive child shells.

## Architecture and domains

- [`native-cross-harness-plugins.md`](native-cross-harness-plugins.md): migrate plugin generation to `agent-plugin-adapters` and remove `--exec` shell wrappers once native session environment hooks land upstream.
