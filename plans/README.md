# Plans

Active multi-step plans for `nix-devshell-cached-exports` live under `plans/` as declarative Markdown graphs.
Run `plans status` for rollups and `plans ready` for unblocked work waves.

## Active plans

| Plan | Kind | Essence |
| --- | --- | --- |
| [Cross-harness plugins](cross-harness-plugins/_0-overview.md) | Architecture / packaging | Generate Claude Code and Antigravity plugins from one shared `agent-plugin-adapters` definition and retire `--exec` shell wrappers once Antigravity exposes native session environment hooks. |

## Boundaries & cross-plan order

- **Cross-harness plugins:** Scoped to harness plugin packaging and session-environment export delivery; cached devshell export generation itself stays unchanged.
