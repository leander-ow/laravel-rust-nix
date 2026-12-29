# VM test for HTTPS: the app's nginx virtual host with ACME and forceSSL, against
# pebble, a local ACME server, set up by the module the NixOS ACME tests use.
{ self, pkgs }:

let
  example = self.packages.${pkgs.stdenv.hostPlatform.system}.example;
  domain = "shop.test";
in
pkgs.testers.runNixOSTest {
  name = "laravel-rust-https";

  nodes = {
    acme =
      { ... }:
      {
        imports = [ "${pkgs.path}/nixos/tests/common/acme/server" ];
      };

    server =
      { ... }:
      {
        imports = [
          self.nixosModules.default
          "${pkgs.path}/nixos/tests/common/acme/client"
        ];

        virtualisation.memorySize = 2048;

        networking.firewall.allowedTCPPorts = [
          80
          443
        ];
        # curl on this node reaches nginx directly.
        networking.hosts."127.0.0.1" = [ domain ];

        systemd.services.laravel-secrets = {
          before = [ "laravel-rust-shop-setup.service" ];
          requiredBy = [ "laravel-rust-shop-setup.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            mkdir -p /run/secrets
            umask 077
            echo "APP_KEY=base64:$(head -c 32 /dev/urandom | base64)" > /run/secrets/shop.env
          '';
        };

        services.laravel-rust.apps.shop = {
          package = example;
          url = "https://${domain}";
          environmentFile = "/run/secrets/shop.env";
          database.createLocally = true;
          nginx.enable = true;
        };

        services.nginx.virtualHosts.${domain} = {
          enableACME = true;
          forceSSL = true;
        };
      };
  };

  testScript = ''
    acme.wait_for_unit("pebble.service")
    server.wait_for_unit("laravel-rust-shop.service")
    server.wait_for_unit("nginx.service")

    with subtest("the app answers over HTTPS with a certificate from the ACME server"):
        # pebble signs certificates with a root it creates at startup and serves on
        # its management port. Trusting only that root proves the certificate came
        # from pebble. Until the order completes, nginx serves a self-signed
        # placeholder that curl rejects.
        server.succeed(
            "curl -fsS https://acme.test:15000/roots/0 > /tmp/pebble.crt"
            " && curl -fsS https://acme.test:15000/intermediates/0 >> /tmp/pebble.crt"
        )
        server.wait_until_succeeds(
            "curl -fsS --cacert /tmp/pebble.crt -o /dev/null https://${domain}/up", timeout=60
        )

    with subtest("HTTP redirects to HTTPS"):
        location = server.succeed(
            "curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' http://${domain}/up"
        )
        assert location == "301 https://${domain}/up", location
  '';
}
