{
  dune2nix,
  gmp,
  lib,
  pkg-config,
  pkgconf,
  stdenv,
  zlib,
}:
dune2nix.mkDuneProject {
  duneSeparateDeps = true;
  duneTreeshakeDeps = true;
  src = ./.;
  nativeBuildInputs = [ pkg-config ] ++ lib.optionals stdenv.hostPlatform.isDarwin [ pkgconf ];
  buildInputs = [
    gmp
    zlib
  ];
}
