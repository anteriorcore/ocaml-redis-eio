{
  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    flake-parts.url = "github:hercules-ci/flake-parts";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    anterior-tools = {
      url = "github:anteriorcore/tools";
      inputs.treefmt-nix.follows = "treefmt-nix";
      inputs.flake-parts.follows = "flake-parts";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    dune2nix = {
      url = "github:anteriorcore/dune2nix";
      inputs.flake-parts.follows = "flake-parts";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.treefmt-nix.follows = "treefmt-nix";
    };
    systems.url = "github:nix-systems/default";
  };

  outputs =
    { flake-parts, ... }@inputs:
    let
      mainModule = {
        perSystem =
          {
            config,
            pkgs,
            system,
            ...
          }:
          let
            dune2nix = pkgs.callPackage inputs.dune2nix.lib.dune2nix { };
          in
          {
            _module.args.pkgs = import inputs.nixpkgs {
              inherit system;
              overlays = [ inputs.dune2nix.overlays.dune ];
            };
            treefmt = {
              programs.keep-sorted.enable = true;
              programs.nixfmt = {
                enable = true;
                strict = true;
              };
              programs.ocamlformat.enable = true;
            };
            packages = {
              default = pkgs.callPackage ./package.nix { inherit dune2nix; };
              integration-tests = pkgs.callPackage ./test/integration/nixos.nix {
                inherit (config.packages.default) installedTests;
                flake-inputs = inputs;
              };
            };
            checks = {
              inherit (config.packages) default;
            }
            // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
              inherit (config.packages) integration-tests;
            };
          };
      };
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = import inputs.systems;
      imports = [
        inputs.treefmt-nix.flakeModule
        mainModule
      ];
    };
}
