# Shell hook printed by `nix-devshell-cached-exports --shell-hook`.
# Runs in bash 3.2, zsh and POSIX sh.
if command -v nix-devshell-cached-exports >/dev/null 2>&1; then
  eval "$(nix-devshell-cached-exports --max-wait 10 </dev/null)"
fi
cd() {
  if [ -n "${BASH_VERSION-}" ] || [ -n "${ZSH_VERSION-}" ]; then
    builtin cd "$@" || return
  else
    command cd "$@" || return
  fi
  if command -v nix-devshell-cached-exports >/dev/null 2>&1; then
    eval "$(nix-devshell-cached-exports --max-wait 10 </dev/null)"
  fi
  return 0
}
