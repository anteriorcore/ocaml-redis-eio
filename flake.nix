{
  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";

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
    flake-parts.url = "github:hercules-ci/flake-parts";
    process-compose-flake.url = "github:Platonic-Systems/process-compose-flake";
    services-flake.url = "github:juspay/services-flake";
    systems.url = "github:nix-systems/default";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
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
            inherit
              (import ./flake-local.nix {
                inherit pkgs;
                flake-inputs = inputs;
              })
              dune2nix
              redis-eio
              ;
          in
          {
            _module.args.pkgs = import inputs.nixpkgs {
              inherit system;
              overlays = [ inputs.dune2nix.overlays.dune ];
            };
            process-compose.redis = {
              imports = [ inputs.services-flake.processComposeModules.default ];
              config = {
                services.redis.r1 = {
                  enable = true;
                  bind = "127.0.0.1 -::1";
                  extraConfig = ''
                    loglevel verbose
                  '';
                };
                settings.processes.redis-monitor = {
                  command = ''
                    ${pkgs.redis}/bin/redis-cli MONITOR
                  '';
                  depends_on.r1.condition = "process_healthy";
                };
                cli.options.no-server = true;
              };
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
              default = redis-eio;
              integration-tests = pkgs.callPackage ./test/integration/nixos.nix { flake-inputs = inputs; };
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
        inputs.process-compose-flake.flakeModule
        inputs.treefmt-nix.flakeModule
        mainModule
      ];
    };
}
