# Get all tools in a flake context, instantiated for a particular system.
# Unconventional, but necessary for the cross-system dance between a potential
# darwin host, and runnixostest (which is always linux).

{ flake-inputs, pkgs }:
let
  inherit (pkgs.stdenv.hostPlatform) system;
in
rec {
  dune2nix = pkgs.callPackage flake-inputs.dune2nix.lib.dune2nix { };
  anterior-tools = flake-inputs.anterior-tools.packages.${system};
  redis-eio = pkgs.callPackage ./package.nix { inherit dune2nix; };
}
