# Non-interactive bash startup wrapper used by `nix-devshell-cached-exports --exec`.
# Restores the caller's BASH_ENV, chains it if present, and loads the shell hook
# for non-interactive shells.
if [[ -n ${__NDCE_ORIG_BASH_ENV_SET-} ]]; then
  export BASH_ENV="$__NDCE_ORIG_BASH_ENV"
else
  unset BASH_ENV
fi
unset __NDCE_ORIG_BASH_ENV __NDCE_ORIG_BASH_ENV_SET

if [[ -n ${BASH_ENV-} && -f $BASH_ENV ]] && [[ ! $BASH_ENV -ef ${BASH_SOURCE[0]} ]]; then
  # shellcheck source=/dev/null
  source "$BASH_ENV"
fi

case $- in
*i*) ;;
*)
  case ${0##*/} in
  nix-devshell-cached-exports) ;;
  *)
    if command -v nix-devshell-cached-exports >/dev/null 2>&1; then
      eval "$(nix-devshell-cached-exports --shell-hook </dev/null)" || true
    fi
    ;;
  esac
  ;;
esac
