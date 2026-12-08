{
  dune2nix,
  gmp,
  installShellFiles,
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
  nativeBuildInputs = [
    installShellFiles
    pkg-config
  ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [ pkgconf ];
  buildInputs = [
    gmp
    zlib
  ];
  postInstall = ''
    (
      addToSearchPath PATH $out/bin
      COMMAND_OUTPUT_INSTALLATION_BASH=1 my-app > completions.bash
      installShellCompletion --bash --name my-app completions.bash
    )
  '';
}
