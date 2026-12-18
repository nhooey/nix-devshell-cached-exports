{
  inputs,
  self,
  ...
}:
{
  imports = [
    inputs.devshell.flakeModule
    inputs.treefmt-nix.flakeModule
    inputs.nix-dev-modules.flakeModules.default
  ];

  perSystem =
    {
      pkgs,
      self',
      system,
      ...
    }:
    let
      testInputs = with pkgs; [
        bash
        bats
        coreutils
        git
        gnugrep
        jq
        parallel
        util-linux
        zsh
      ];
    in
    {
      checks = {
        shellcheck =
          pkgs.runCommand "nix-devshell-cached-exports-shellcheck"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.shellcheck
              ];
            }
            ''
              bash ${self}/scripts/ndce-dev lint
              touch $out
            '';

        # Sandbox-safe suite: `nix` and `nix-shell` are stubs, since nix
        # cannot enter a devshell inside a build. `tests/integration/e2e.bats` covers
        # the same scenarios with real nix, run locally via `ndce-dev e2e`.
        unit = pkgs.runCommand "nix-devshell-cached-exports-unit" { nativeBuildInputs = testInputs; } ''
          cp -r ${self} src
          chmod -R u+w src
          cd src
          patchShebangs bin hooks plugins scripts share tests
          export HOME=$TMPDIR/home
          mkdir -p "$HOME"
          # Prevent a host /etc/zshenv (e.g. nix-darwin) from resetting PATH in zsh tests.
          export __ETC_ZSHENV_SOURCED=1
          export NDCE_TEST_PLUGIN_SOURCE=${self}
          scripts/ndce-dev test --timing --jobs "''${NIX_BUILD_CORES:-4}"
          touch $out
        '';

        package = self'.packages.default;
        antigravity-plugin = self'.packages.antigravity-plugin;

        # The darwin module, evaluated against stubs of the nix-darwin
        # options it reads and sets; see tests/unit/darwin-module.nix.
        darwin-module = import ../tests/unit/darwin-module.nix {
          inherit pkgs;
          darwinModule = self.darwinModules.default;
          package = self'.packages.default;
        };
      };

      nixDevModules = {
        analysisShell = {
          enable = true;
          name = "nix-devshell-cached-exports-analysis";
          languages = [ ];
        };

        treefmtPresets = {
          enable = true;
          markdown = false;
          markdownSentencePerLinePkg = inputs.document-skills.packages.${system}.markdown-sentence-per-line;
        };
      };

      treefmt = {
        # `checks.shellcheck` runs `scripts/ndce-dev lint` (`shellcheck --shell=bash`)
        # over the repository's explicit file list, including sourced fragments without shebangs.
        programs.shellcheck.enable = false;
        settings = {
          formatter.shfmt.includes = [
            "bin/nix-devshell-cached-exports"
            "hooks/*.sh"
            "plugins/antigravity/*.sh"
            "scripts/*"
            "share/nix-devshell-cached-exports/*.sh"
            "tests/fixtures/shell/*.sh"
            "tests/fixtures/stub-envs/*.sh"
            "tests/helpers/*.bash"
            "tests/stubs/*"
          ];
          global.excludes = [
            ".agents/**"
            ".claude/**"
          ];
        };
      };

      # numtide/devshell installs its launcher as $DEVSHELL_DIR/bin/<name>,
      # so the name must not be the command's: inside this devshell it would
      # shadow the real command, and with no arguments start an interactive
      # shell that waits on stdin.
      devshells.default = {
        name = "nix-devshell-cached-exports-dev";
        packages = testInputs ++ [
          pkgs.shellcheck
          pkgs.shfmt
        ];

        # One tool with subcommands, kept in scripts/ndce-dev.
        commands = [
          {
            category = "dev";
            name = "ndce-dev";
            help = "lint, fmt, test, e2e, check, bump-plugin-version (ndce-dev --help)";
            command = ''exec "$PRJ_ROOT/scripts/ndce-dev" "$@"'';
          }
        ];
      };
    };
}
