# VM test for the NixOS module and the package built by lib/build.nix.
{ self, pkgs }:

let
  inherit (pkgs) lib;

  example = self.packages.${pkgs.stdenv.hostPlatform.system}.example;

  # A "new version" for the deploy test: the same app under a new store path.
  # That is what makes NixOS restart the units; the test checks the restart
  # behaviour, not that the new code differs. Building a second binary would
  # double the build time for no extra coverage.
  exampleV2 = pkgs.runCommand "${example.pname}-0.1.1" {
    inherit (example) pname meta;
    version = "0.1.1";
  } "cp -r ${example} $out";

  # The same app without translations, like a release that drops lang/.
  exampleNoLang =
    pkgs.runCommand "${example.pname}-no-lang"
      {
        inherit (example) pname meta;
        version = "0.1.0";
      }
      ''
        cp -r ${example} $out
        chmod -R u+w $out
        rm -r $out/share/${example.pname}/lang
      '';

  dataDir = app: "/var/lib/laravel-rust/${app}";
  storage = app: "${dataDir app}/storage";
in
pkgs.testers.runNixOSTest {
  name = "laravel-rust-basic";

  nodes.machine =
    { ... }:
    {
      imports = [ self.nixosModules.default ];

      virtualisation.memorySize = 2048;

      # Stands in for a secret manager such as agenix or sops-nix: creates the
      # environment files at boot, outside the Nix store.
      systemd.services.laravel-secrets = {
        before = [
          "laravel-rust-example-setup.service"
          "laravel-rust-second-setup.service"
        ];
        requiredBy = [
          "laravel-rust-example-setup.service"
          "laravel-rust-second-setup.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          mkdir -p /run/secrets
          for app in example second; do
            umask 077
            {
              echo "APP_KEY=base64:$(head -c 32 /dev/urandom | base64)"
              echo "CANARY_SECRET=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
            } > /run/secrets/$app.env
          done
        '';
      };

      services.laravel-rust.apps = {
        example = {
          package = example;
          url = "http://localhost";
          environmentFile = "/run/secrets/example.env";
          database.createLocally = true;
          nginx.enable = true;
          queue.workers = 2;
          environment = {
            DEMO_STRING = "from nix";
            DEMO_INT = 3;
            DEMO_BOOL = true;
            # Selects lang/de.json.
            APP_LOCALE = "de";
          };
        };

        second = {
          package = example;
          url = "http://localhost";
          port = 8001;
          environmentFile = "/run/secrets/second.env";
          database.createLocally = true;
          scheduler.enable = false;
        };
      };

      specialisation = {
        v2.configuration.services.laravel-rust.apps.example.package = lib.mkForce exampleV2;

        no-lang.configuration.services.laravel-rust.apps.example.package = lib.mkForce exampleNoLang;

        # Points the app at a database that does not exist, so migrations fail.
        broken-db.configuration.services.laravel-rust.apps.example.environment.DATABASE_URL =
          "postgres://nobody@localhost/nowhere?host=/run/postgresql&sslmode=disable";
      };
    };

  # Store paths and directories for tests/basic.py, which runs in the test driver.
  testScript = ''
    EXAMPLE = "${example}"
    EXAMPLE_EXE = "${lib.getExe example}"
    EXAMPLE_SHARE = "${example}/share/${example.pname}"
    EXAMPLE_V2 = "${exampleV2}"
    EXAMPLE_NO_LANG = "${exampleNoLang}"
    EXAMPLE_DATA = "${dataDir "example"}"
    EXAMPLE_STORAGE = "${storage "example"}"
    SECOND_STORAGE = "${storage "second"}"
  ''
  + builtins.readFile ./basic.py;
}
