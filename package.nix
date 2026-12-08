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
  outputs = [
    "out"
    "installedTests"
  ];
  postInstall = ''
    # set -x
    # echo $outputs
    # echo "$installedTests"
    install -Dm755 _build/$context/test/integration/integration_test.exe \
      "$installedTests/bin/redis-eio-integration-test"
  '';
  nativeBuildInputs = [ pkg-config ] ++ lib.optionals stdenv.hostPlatform.isDarwin [ pkgconf ];
  buildInputs = [
    gmp
    zlib
  ];
}
