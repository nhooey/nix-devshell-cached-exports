#!/usr/bin/env bash
# Test stub for `nix-devshell-cached-exports` used by tests/unit/hooks.bats.
#
# Configured via environment variables:
#   NDCE_STUB_LOG         path to record invocations (.print-key for --print-key)
#   NDCE_STUB_REPO_ROOT   repository root providing share/.../shell-hook.sh
#   NDCE_STUB_HELP        stdout for --help
#   NDCE_STUB_NO_PROJECT  when non-empty, --print-key emits nothing
#   NDCE_STUB_RELEASE     when non-empty, wait until this path exists (<=10 s)
set -euo pipefail

if [ "${1-}" = --help ]; then
  printf '%s\n' "${NDCE_STUB_HELP-}"
  exit 0
fi
if [ "${1-}" = --print-key ]; then
  echo "$*" >>"${NDCE_STUB_LOG}.print-key"
  [ -n "${NDCE_STUB_NO_PROJECT-}" ] || echo 0123456789abcdef
  exit 0
fi
if [ "${1-}" = --shell-hook ]; then
  cat -- "${NDCE_STUB_REPO_ROOT}/share/nix-devshell-cached-exports/shell-hook.sh"
  exit 0
fi
if [ -n "${NDCE_STUB_RELEASE-}" ]; then
  for _ in $(seq 100); do
    if [ -e "$NDCE_STUB_RELEASE" ]; then
      break
    fi
    sleep 0.1
  done
fi
echo called >>"$NDCE_STUB_LOG"
echo 'export NDCE_STUB_OK=1'
