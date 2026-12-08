{
  testers,
  installedTests,
  flake-inputs,
}:
testers.runNixOSTest {
  name = "redis-eio-integration";

  nodes.redis =
    { config, pkgs, ... }:
    let
      anterior-tools = flake-inputs.anterior-tools.packages.${pkgs.stdenv.hostPlatform.system};
    in
    {
      services.redis.servers."" = {
        enable = true;
        bind = "0.0.0.0";
        openFirewall = true;
        logLevel = "notice";
        settings.protected-mode = false;
      };
      systemd.services.redis = {
        path = [ anterior-tools.wait-for-port ];
        postStart = ''
          wait-for-port ${toString config.services.redis.servers."".port}
        '';
      };
    };

  nodes.tester.environment.systemPackages = [ installedTests ];

  testScript = ''
    start_all()
    redis.wait_for_unit("multi-user.target")
    tester.succeed("redis-eio-integration-test redis://redis:6379")
  '';
}
