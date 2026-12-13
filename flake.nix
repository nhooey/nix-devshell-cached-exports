{
  description = "Print a Nix devshell's environment as cached export statements, loadable by any shell for the cost of a cat";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    systems.url = "github:nix-systems/default";

    # `agent-skills-nix` is the builder library, not a skill — it provides the
    # `flakeModules.devshellSkills` flake-parts module that wires the dev-shell
    # skill set in below. That module bundles numtide/devshell, so this flake
    # needs no `devshell` input of its own. The skill sources themselves are NOT
    # inputs here: they live only in the `skills-devshell/` sub-flake's lock,
    # which this dev shell invokes at RUNTIME (never as a root input), keeping
    # this flake a leaf with zero skill inputs.
    agent-skills-nix = {
      url = "github:nhooey/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    document-skills = {
      url = "github:nhooey/document-skills";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        systems.follows = "systems";
        flake-parts.follows = "flake-parts";
        treefmt-nix.follows = "treefmt-nix";
        agent-skills-nix.follows = "agent-skills-nix";
      };
    };
  };

  outputs =
    inputs@{
      flake-parts,
      systems,
      ...
    }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = import systems;

      imports = [
        inputs.agent-skills-nix.flakeModules.devshellSkills
        inputs.treefmt-nix.flakeModule
      ];

      # numtide/devshell installs its launcher as $DEVSHELL_DIR/bin/<name>,
      # so the name must not be the command's: inside this devshell it would
      # shadow the real command, and with no arguments start an interactive
      # shell that waits on stdin.
      agent-skills-nix.devshellSkills = {
        name = "nix-devshell-cached-exports-dev";
      };

      # services.nix-devshell-cached-exports.prune: a weekly `--prune` from a
      # launchd user agent (modules/darwin.nix).
      flake.darwinModules.default = import ./modules/darwin.nix { inherit (inputs) self; };

      perSystem =
        {
          pkgs,
          config,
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
          packages = {
            default = pkgs.callPackage ./package.nix { };
            antigravity-plugin = pkgs.runCommand "nix-devshell-cached-exports-antigravity-plugin" { } ''
              mkdir --parents "$out"
              cp ${./plugins/antigravity/plugin.json} "$out/plugin.json"
              cp ${./plugins/antigravity/hooks.json} "$out/hooks.json"
              cp ${./plugins/antigravity/session-start.sh} "$out/session-start.sh"
              cp ${./hooks/common.sh} "$out/common.sh"
              chmod u+x "$out/session-start.sh"
            '';
          };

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
                  bash ${./.}/scripts/ndce-dev lint
                  touch $out
                '';

            # Sandbox-safe suite: `nix` and `nix-shell` are stubs, since nix
            # cannot enter a devshell inside a build. `tests/e2e.bats` covers
            # the same scenarios with real nix, run locally via `ndce-dev e2e`.
            unit = pkgs.runCommand "nix-devshell-cached-exports-unit" { nativeBuildInputs = testInputs; } ''
              cp -r ${./.} src
              chmod -R u+w src
              cd src
              patchShebangs bin hooks plugins scripts share tests
              export HOME=$TMPDIR/home
              mkdir -p "$HOME"
              # Prevent a host /etc/zshenv (e.g. nix-darwin) from resetting PATH in zsh tests.
              export __ETC_ZSHENV_SOURCED=1
              export NDCE_TEST_PLUGIN_SOURCE=${./.}
              scripts/ndce-dev test --timing --jobs "''${NIX_BUILD_CORES:-4}"
              touch $out
            '';

            package = config.packages.default;
            antigravity-plugin = config.packages.antigravity-plugin;

            # The darwin module, evaluated against stubs of the nix-darwin
            # options it reads and sets; see tests/darwin-module.nix.
            darwin-module = import ./tests/darwin-module.nix {
              inherit pkgs;
              darwinModule = inputs.self.darwinModules.default;
              package = config.packages.default;
            };
          };

          treefmt = {
            projectRootFile = "flake.nix";
            programs = {
              nixfmt.enable = true;
              shfmt = {
                enable = true;
                indent_size = 2;
              };
            };
            settings.formatter.shfmt.includes = [
              "bin/nix-devshell-cached-exports"
              "hooks/*.sh"
              "plugins/antigravity/*.sh"
              "scripts/*"
              "share/nix-devshell-cached-exports/*.sh"
              "tests/stubs/*"
            ];
            settings.formatter.markdown-sentence-per-line = {
              command = pkgs.lib.getExe inputs.document-skills.packages.${system}.markdown-sentence-per-line;
              includes = [ "*.md" ];
            };
          };

          devshells.default = {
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
    };
}
