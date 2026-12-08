{ testers, flake-inputs }:
let
  certs = import (flake-inputs.nixpkgs + "/nixos/tests/common/acme/server/snakeoil-certs.nix");
  tlsPort = 6380;
in
testers.runNixOSTest {
  name = "redis-eio-integration";

  nodes.redis =
    { config, pkgs, ... }:
    let
      inherit (import ../../flake-local.nix { inherit pkgs flake-inputs; }) anterior-tools;
    in
    {
      services.redis.servers."" = {
        enable = true;
        bind = "0.0.0.0";
        openFirewall = true;
        logLevel = "notice";
        settings = {
          protected-mode = false;
          tls-port = tlsPort;
          tls-cert-file = "${certs.${certs.domain}.cert}";
          tls-key-file = "${certs.${certs.domain}.key}";
          tls-ca-cert-file = "${certs.ca.cert}";
          tls-auth-clients = false;
        };
      };
      networking.firewall.allowedTCPPorts = [ tlsPort ];
      systemd.services.redis = {
        path = [ anterior-tools.wait-for-port ];
        postStart = ''
          wait-for-port ${toString config.services.redis.servers."".port}
          wait-for-port ${toString tlsPort}
        '';
      };
    };

  nodes.tester =
    { pkgs, nodes, ... }:
    let
      inherit (import ../../flake-local.nix { inherit pkgs flake-inputs; }) redis-eio;
    in
    {
      environment.systemPackages = [ redis-eio.installedTests ];
      networking.hosts.${nodes.redis.networking.primaryIPAddress} = [ certs.domain ];
      security.pki.certificateFiles = [ certs.ca.cert ];
    };

  testScript = ''
    start_all()
    redis.wait_for_unit("multi-user.target")
    tester.wait_for_unit("multi-user.target")

    tester.succeed("redis-eio-integration-test redis://redis:6379")
    tester.succeed("redis-eio-integration-test rediss://${certs.domain}:${toString tlsPort}")
  '';
}
