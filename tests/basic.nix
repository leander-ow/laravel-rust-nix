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

        # Points the app at a database that does not exist, so migrations fail.
        broken-db.configuration.services.laravel-rust.apps.example.environment.DATABASE_URL =
          "postgres://nobody@localhost/nowhere?host=/run/postgresql&sslmode=disable";
      };
    };

  testScript = ''
    def wait_for_app(app, port, workers=1):
        machine.wait_for_unit(f"laravel-rust-{app}-setup.service")
        machine.wait_for_unit(f"laravel-rust-{app}.service")
        for n in range(1, workers + 1):
            machine.wait_for_unit(f"laravel-rust-{app}-queue-{n}.service")
        machine.wait_for_open_port(port)

    def main_pid(unit):
        return machine.succeed(f"systemctl show -P MainPID {unit}").strip()

    def started_at(unit):
        return machine.succeed(f"systemctl show -P ExecMainStartTimestampMonotonic {unit}").strip()

    def switch(generation):
        machine.succeed(f"{generation}/bin/switch-to-configuration test")
        wait_for_app("example", 8000, workers=2)
        machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8000/up")

    def environ(pid):
        return machine.succeed(f"tr '\\0' '\\n' < /proc/{pid}/environ")

    machine.wait_for_unit("multi-user.target")
    wait_for_app("example", 8000, workers=2)
    wait_for_app("second", 8001)

    with subtest("the package contains the binary, the frontend build and the views"):
        machine.succeed("test -x ${lib.getExe example}")
        machine.succeed("test -f ${example}/share/${example.pname}/public/build/manifest.json")
        machine.succeed("test -f ${example}/share/${example.pname}/resources/views/app.html")

    with subtest("the web server answers on /up and /"):
        machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8000/up")
        machine.succeed("curl -fsS -o /dev/null http://localhost:8000/")

    with subtest("nginx proxies to the app"):
        machine.wait_for_unit("nginx.service")
        machine.succeed("curl -fsS -o /dev/null http://localhost/up")

    with subtest("migrations ran and the tables exist"):
        for db in ["laravel-example", "laravel-second"]:
            tables = machine.succeed(f"sudo -u postgres psql -d {db} -tAc '\\dt'")
            for table in ["users", "sessions", "cache", "jobs"]:
                assert table in tables, f"{table} missing in {db}: {tables}"

    with subtest("a job dispatched over HTTP is processed by the queue worker"):
        machine.succeed("curl -fsS -X POST http://localhost:8000/api/markers/job")
        machine.wait_until_succeeds("test -f ${storage "example"}/app/markers/job", timeout=30)

    with subtest("a scheduled task runs within two minutes"):
        machine.wait_until_succeeds(
            "test -f ${storage "example"}/app/markers/schedule", timeout=120
        )

    with subtest("no secret from the environment files is in the Nix store"):
        # Control: the same search finds a value that the unit files do contain.
        assert machine.succeed(
            "nix-store -qR /run/current-system | xargs grep -rlsF -- 'SERVER_PORT=8001' || true"
        ), "the store search finds nothing at all"
        for app in ["example", "second"]:
            for var in ["APP_KEY", "CANARY_SECRET"]:
                value = machine.succeed(f"sed -n 's/^{var}=//p' /run/secrets/{app}.env").strip()
                assert value, f"{var} missing in /run/secrets/{app}.env"
                hits = machine.succeed(
                    f"nix-store -qR /run/current-system | xargs grep -rlsF -- '{value}' || true"
                )
                assert hits == "", f"{var} of {app} found in the store: {hits}"

    with subtest("two apps run side by side"):
        machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8001/up")
        machine.succeed("id laravel-example && id laravel-second")
        assert "laravel-second" in machine.succeed("stat -c %U ${storage "second"}")

    with subtest("the web server listens on 127.0.0.1 only by default"):
        local = machine.succeed("ss -Htln 'sport = :8000' | awk '{print $4}'").split()
        assert local == ["127.0.0.1:8000"], local

    with subtest("environment sets variables for every process"):
        for unit in ["laravel-rust-example.service", "laravel-rust-example-queue-2.service"]:
            env = environ(main_pid(unit))
            for line in [
                "DEMO_STRING=from nix",
                "DEMO_INT=3",
                "DEMO_BOOL=true",
                "APP_ENV=production",
            ]:
                assert line in env, f"{line} missing for {unit}"

    with subtest("the scheduler can be turned off"):
        machine.fail("systemctl cat laravel-rust-second-scheduler.timer")
        machine.succeed("systemctl is-active laravel-rust-example-scheduler.timer")

    with subtest("the app runs as its own user and can only write to its data directory"):
        pid = main_pid("laravel-rust-example.service")
        assert machine.succeed(f"ps -o user= -p {pid}").strip() == "laravel-example"
        machine.succeed(f"nsenter -t {pid} -m -- touch ${storage "example"}/write-test")
        machine.fail(f"nsenter -t {pid} -m -- touch /var/lib/escape")
        machine.fail(f"nsenter -t {pid} -m -- touch /etc/escape")

    with subtest("a crashed web server is restarted"):
        pid = main_pid("laravel-rust-example.service")
        machine.succeed(f"kill -9 {pid}")
        machine.wait_until_succeeds(
            f"[ \"$(systemctl show -P MainPID laravel-rust-example.service)\" != {pid} ]"
            " && curl -fsS -o /dev/null http://127.0.0.1:8000/up",
            timeout=30,
        )

    with subtest("deploying a new version keeps storage/ and restarts every process"):
        machine.succeed("echo upload > ${storage "example"}/app/upload.txt")
        processes = [
            "laravel-rust-example.service",
            "laravel-rust-example-queue-1.service",
            "laravel-rust-example-queue-2.service",
        ]
        before = {unit: main_pid(unit) for unit in processes}
        setup_before = started_at("laravel-rust-example-setup.service")
        second_before = main_pid("laravel-rust-second.service")

        switch("/run/booted-system/specialisation/v2")

        assert "${exampleV2}" in machine.succeed("readlink ${dataDir "example"}/public")
        setup_after = started_at("laravel-rust-example-setup.service")
        assert setup_after != setup_before, "migrations did not run again"
        for unit, pid in before.items():
            assert main_pid(unit) != pid, f"{unit} was not restarted"
        second_after = main_pid("laravel-rust-second.service")
        assert second_after == second_before, "the other app was restarted"
        machine.succeed("grep -q upload ${storage "example"}/app/upload.txt")
        machine.succeed("rm ${storage "example"}/app/markers/job")
        machine.succeed("curl -fsS -X POST http://localhost:8000/api/markers/job")
        machine.wait_until_succeeds("test -f ${storage "example"}/app/markers/job", timeout=30)

    with subtest("rolling back to the previous generation works with no extra steps"):
        switch("/run/booted-system")
        assert "${example}" in machine.succeed("readlink ${dataDir "example"}/public")
        machine.succeed("grep -q upload ${storage "example"}/app/upload.txt")

    with subtest("failed migrations keep the web server and workers down"):
        # switch-to-configuration exits non-zero because the setup unit fails.
        machine.execute(
            "/run/booted-system/specialisation/broken-db/bin/switch-to-configuration test"
        )
        machine.wait_until_succeeds(
            "systemctl is-failed laravel-rust-example-setup.service", timeout=30
        )
        machine.fail("systemctl is-active laravel-rust-example.service")
        machine.fail("systemctl is-active laravel-rust-example-queue-1.service")
        machine.fail("curl -fsS -o /dev/null http://127.0.0.1:8000/up")
        machine.succeed("curl -fsS -o /dev/null http://127.0.0.1:8001/up")
        switch("/run/booted-system")

    with subtest("the helper runs app commands as the app user"):
        # migrate:status only connects because peer authentication accepts the app user.
        status = machine.succeed("laravel-rust-example migrate:status")
        assert "create_jobs_table" in status, status
  '';
}
