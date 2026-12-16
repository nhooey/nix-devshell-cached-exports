{
  description = "Print a Nix devshell's environment as cached export statements, loadable by any shell for the cost of a cat";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    systems.url = "github:nix-systems/default";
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
        inputs.flake-parts.flakeModules.partitions
      ];

      partitionedAttrs = {
        checks = "dev";
        devShells = "dev";
        formatter = "dev";
      };

      partitions.dev = {
        extraInputsFlake = ./dev;
        module = {
          imports = [
            ./dev/flake-module.nix
          ];
        };
      };

      # services.nix-devshell-cached-exports.prune: a weekly `--prune` from a
      # launchd user agent (modules/darwin/default.nix).
      flake.darwinModules.default = import ./modules/darwin { inherit (inputs) self; };

      perSystem =
        {
          pkgs,
          ...
        }:
        {
          packages = {
            default = pkgs.callPackage ./pkgs/nix-devshell-cached-exports { };
            antigravity-plugin = pkgs.runCommand "nix-devshell-cached-exports-antigravity-plugin" { } ''
              mkdir --parents "$out"
              cp ${./plugins/antigravity/plugin.json} "$out/plugin.json"
              cp ${./plugins/antigravity/hooks.json} "$out/hooks.json"
              cp ${./plugins/antigravity/session-start.sh} "$out/session-start.sh"
              cp ${./hooks/common.sh} "$out/common.sh"
              chmod u+x "$out/session-start.sh"
            '';
          };
        };
    };
}
