#!/usr/bin/env bash
# Test stub for an unrelated `worktrees` program on PATH that records
# invocations to $HOME/worktrees.log.
set -euo pipefail

echo "worktrees $*" >>"$HOME/worktrees.log"
