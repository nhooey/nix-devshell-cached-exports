# Non-interactive zsh startup wrapper used by `nix-devshell-cached-exports --exec`.
# Restores the caller's ZDOTDIR, chains the user's .zshenv, and loads the shell
# hook only in non-interactive shells.
if [[ -n "${__NDCE_ORIG_ZDOTDIR_SET-}" ]]; then
  export ZDOTDIR="$__NDCE_ORIG_ZDOTDIR"
else
  unset ZDOTDIR
fi
unset __NDCE_ORIG_ZDOTDIR __NDCE_ORIG_ZDOTDIR_SET

__ndce_self=${${(%):-%x}:A}
if [[ -n "${ZDOTDIR:-${HOME-}}" ]]; then
  __ndce_user_zshenv="${ZDOTDIR:-$HOME}/.zshenv"
  if [[ -f "$__ndce_user_zshenv" && "${__ndce_user_zshenv:A}" != "$__ndce_self" ]]; then
    builtin source "$__ndce_user_zshenv"
  fi
  unset __ndce_user_zshenv
fi
unset __ndce_self

if [[ ! -o interactive ]]; then
  if command -v nix-devshell-cached-exports >/dev/null 2>&1; then
    eval "$(nix-devshell-cached-exports --shell-hook </dev/null)" || true
  fi
fi
