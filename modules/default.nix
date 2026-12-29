# NixOS module for Laravel Rust apps.
#
# Per app <name>, it defines these units:
#   laravel-rust-<name>-setup     oneshot: links the package into dataDir, runs migrations
#   laravel-rust-<name>           the web server
#   laravel-rust-<name>-queue-<n> queue workers
#   laravel-rust-<name>-scheduler schedule:work, which starts schedule:run every minute
# The other units require the setup unit, so they do not start when migrations fail.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    types
    mkOption
    mkEnableOption
    mkIf
    mkMerge
    concatMapAttrs
    mapAttrs'
    nameValuePair
    optional
    optionalAttrs
    ;

  cfg = config.services.laravel-rust;

  appOpts =
    { name, config, ... }:
    {
      options = {
        package = mkOption {
          type = types.package;
          description = "The app package, as built by `lib.buildLaravelRustApp`.";
        };

        url = mkOption {
          type = types.str;
          example = "https://example.com";
          description = ''
            Public URL of the app (`APP_URL`). In production, Laravel only answers requests
            for this host and its subdomains.
          '';
        };

        user = mkOption {
          type = types.str;
          default = "laravel-${name}";
          description = "User the app runs as. The module creates it as a system user.";
        };

        group = mkOption {
          type = types.str;
          default = config.user;
          defaultText = lib.literalExpression "user";
          description = "Group the app runs as. The module creates it.";
        };

        dataDir = mkOption {
          type = types.path;
          default = "/var/lib/laravel-rust/${name}";
          defaultText = lib.literalExpression ''"/var/lib/laravel-rust/''${name}"'';
          description = ''
            Directory the app runs in (`APP_BASE_PATH`). It holds the writable `storage/`
            directory, which persists across deploys, and links to the package's
            `public/`, `resources/` and, if the package has translations, `lang/`.
          '';
        };

        host = mkOption {
          type = types.str;
          default = "127.0.0.1";
          description = ''
            Address the web server listens on (`SERVER_HOST`). The module rejects two apps
            whose addresses overlap on the same port, but does not check other services.
          '';
        };

        port = mkOption {
          type = types.port;
          default = 8000;
          description = "Port the web server listens on (`SERVER_PORT`).";
        };

        environment = mkOption {
          type = types.attrsOf (
            types.oneOf [
              types.str
              types.int
              types.bool
            ]
          );
          default = { };
          example = {
            QUEUE_CONNECTION = "database";
            LOG_LEVEL = "debug";
          };
          description = ''
            Environment variables for every process of the app. These end up in the Nix
            store, so put secrets in {option}`environmentFile`.
          '';
        };

        environmentFile = mkOption {
          type = types.nullOr types.path;
          default = null;
          example = "/run/secrets/my-app.env";
          description = ''
            File with secret environment variables such as `APP_KEY` and `DATABASE_URL`,
            one `NAME=value` per line. systemd reads it at runtime, so it never lands in
            the Nix store. Pass it as a string to keep the file itself out of the store.
          '';
        };

        queue = {
          workers = mkOption {
            type = types.ints.unsigned;
            default = 1;
            description = "Number of `queue:work` processes. 0 runs no worker.";
          };

          extraArgs = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [
              "--queue"
              "high,default"
            ];
            description = "Extra arguments for `queue:work`.";
          };

          stopTimeout = mkOption {
            type = types.ints.positive;
            default = 150;
            description = ''
              Seconds a worker may take to stop, for example on a deploy. A stopping worker lets
              running jobs finish, and a job that times out on its last attempt then runs its
              `failed` hook. Laravel lets a job run for 60 s by default and asks for more than
              twice the longest job timeout. Jobs still running after it are killed.
            '';
          };
        };

        scheduler.enable = mkOption {
          type = types.bool;
          default = true;
          description = "Whether to run `schedule:run` every minute.";
        };

        database.createLocally = mkEnableOption ''
          a local PostgreSQL database and user, both named after {option}`user`. The app
          connects over the Unix socket with peer authentication, so it needs no password,
          and `DATABASE_URL` is set accordingly
        '';

        nginx = {
          enable = mkEnableOption "an nginx virtual host that proxies to the app";

          hostName = mkOption {
            type = types.str;
            default =
              let
                m = builtins.match "[a-z]+://([^/:]+).*" config.url;
              in
              if m == null then name else builtins.head m;
            defaultText = lib.literalMD "the host part of {option}`url`";
            description = ''
              Name of the virtual host. Further settings, such as `enableACME` and
              `forceSSL`, go in `services.nginx.virtualHosts.<hostName>`.
            '';
          };
        };
      };
    };

  baseEnv =
    app:
    {
      APP_BASE_PATH = app.dataDir;
      APP_ENV = "production";
      APP_DEBUG = "false";
      APP_URL = app.url;
      SERVER_HOST = app.host;
      SERVER_PORT = toString app.port;
      LOG_CHANNEL = "stderr";
    }
    // optionalAttrs app.database.createLocally {
      DB_CONNECTION = "postgres";
      # laravel-rust takes the socket directory as a host query parameter.
      DATABASE_URL = "postgres://${app.user}@localhost/${app.user}?host=/run/postgresql&sslmode=disable";
    }
    // lib.mapAttrs (
      _: v: if builtins.isBool v then lib.boolToString v else toString v
    ) app.environment;

  appRoot = app: "${app.package}/share/${app.package.pname}";

  # systemd's default kill timeout is 90 s; the server waits up to
  # SERVER_SHUTDOWN_TIMEOUT (20 s by default) for in-flight requests.
  stopTimeout = 30;

  hardening = {
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectHostname = true;
    ProtectClock = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    NoNewPrivileges = true;
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
      "~@resources"
    ];
    CapabilityBoundingSet = "";
    UMask = "0077";
  };

  serviceBase = app: {
    environment = baseEnv app;
    serviceConfig = hardening // {
      User = app.user;
      Group = app.group;
      WorkingDirectory = app.dataDir;
      ReadWritePaths = [ app.dataDir ];
      EnvironmentFile = optional (app.environmentFile != null) app.environmentFile;
    };
  };

  unitName = name: "laravel-rust-${name}";

  # Requires= makes systemd stop these units when the setup unit stops, and the
  # ordering starts them only after migrations succeeded.
  afterSetup = name: {
    requires = [ "${unitName name}-setup.service" ];
    after = [ "${unitName name}-setup.service" ];
  };

  exe = app: lib.getExe app.package;

  mkApp =
    name: app:
    let
      base = serviceBase app;
      unit = unitName name;
      # The long-running processes, which all require the setup unit.
      processes = [
        "${unit}.service"
      ]
      ++ lib.genList (i: "${unit}-queue-${toString (i + 1)}.service") app.queue.workers
      ++ optional app.scheduler.enable "${unit}-scheduler.service";
    in
    {
      "${unit}-setup" = lib.recursiveUpdate base {
        description = "Laravel Rust app ${name}: link package and run migrations";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
        ]
        ++ optional app.database.createLocally "postgresql-setup.service";
        requires = optional app.database.createLocally "postgresql-setup.service";
        # Retries forever: a database outage should not need a manual restart. The first
        # failed attempt fails the start job, so a deploy does not wait for the retries.
        startLimitIntervalSec = 0;
        # Runs again whenever the package changes, because ExecStart changes with it.
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          # 2 s, growing to 1 min between attempts.
          RestartSec = 2;
          RestartSteps = 5;
          RestartMaxDelaySec = 60;
          ExecStartPre = pkgs.writeShellScript "${unit}-link" ''
            set -eu
            cd ${lib.escapeShellArg app.dataDir}
            ln -sfn ${appRoot app}/public public
            ln -sfn ${appRoot app}/resources resources
            # The app reads its translations from lang/ and silently shows untranslated
            # text without it. A link left from a package that had translations is
            # removed; a directory the admin created is left alone.
            if [ -d ${appRoot app}/lang ]; then
              ln -sfn ${appRoot app}/lang lang
            elif [ -L lang ]; then
              rm lang
            fi
            mkdir -p storage/app storage/logs
          '';
          ExecStart = "${exe app} migrate --force --no-interaction";
          # A failed setup fails the start jobs of the processes for good, so start them
          # here once the migrations succeed, e.g. when a database that was down at boot
          # comes back. Not Wants= or Upholds=: their start jobs would restart this unit at
          # once, skipping RestartSec. "+" runs this as root, because the app user may not
          # start system units.
          ExecStartPost = "+${lib.getExe' config.systemd.package "systemctl"} start --no-block ${lib.escapeShellArgs processes}";
        };
      };

      ${unit} = lib.recursiveUpdate base (
        afterSetup name
        // {
          description = "Laravel Rust app ${name}: web server";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "exec";
            ExecStart = "${exe app} serve";
            Restart = "always";
            RestartSec = 2;
            TimeoutStopSec = stopTimeout;
          }
          // optionalAttrs (app.port < 1024) {
            AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
            CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          };
        }
      );
    }
    // lib.listToAttrs (
      lib.genList (
        i:
        nameValuePair "${unit}-queue-${toString (i + 1)}" (
          lib.recursiveUpdate base (
            afterSetup name
            // {
              description = "Laravel Rust app ${name}: queue worker ${toString (i + 1)}";
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                Type = "exec";
                ExecStart = lib.escapeShellArgs (
                  [
                    (exe app)
                    "queue:work"
                  ]
                  ++ app.queue.extraArgs
                );
                Restart = "always";
                RestartSec = 2;
                TimeoutStopSec = app.queue.stopTimeout;
              };
            }
          )
        )
      ) app.queue.workers
    )
    // optionalAttrs app.scheduler.enable {
      "${unit}-scheduler" = lib.recursiveUpdate base (
        afterSetup name
        // {
          description = "Laravel Rust app ${name}: scheduler";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "exec";
            ExecStart = "${exe app} schedule:work";
            Restart = "always";
            RestartSec = 2;
            TimeoutStopSec = stopTimeout;
          };
        }
      );
    };

  # Runs an app command as the app user with the app's environment, e.g.
  #   sudo laravel-rust-<name> key:generate --show
  mkHelper =
    name: app:
    let
      env = baseEnv app;
    in
    pkgs.writeShellScriptBin (unitName name) ''
      if [ -t 0 ] && [ -t 1 ]; then io=--pty; else io=--pipe; fi
      exec ${lib.getExe' config.systemd.package "systemd-run"} \
        "$io" --wait --collect --quiet --service-type=exec \
        --uid=${lib.escapeShellArg app.user} --gid=${lib.escapeShellArg app.group} \
        --working-directory=${lib.escapeShellArg app.dataDir} \
        ${lib.escapeShellArgs (lib.mapAttrsToList (k: v: "--setenv=${k}=${v}") env)} \
        ${
          lib.optionalString (app.environmentFile != null) (
            lib.escapeShellArg "--property=EnvironmentFile=${app.environmentFile}"
          )
        } \
        -- ${exe app} "$@"
    '';
in
{
  options.services.laravel-rust.apps = mkOption {
    type = types.attrsOf (types.submodule appOpts);
    default = { };
    example = lib.literalExpression ''
      {
        shop = {
          package = inputs.shop.packages.''${pkgs.stdenv.hostPlatform.system}.default;
          url = "https://shop.example.com";
          environmentFile = "/run/secrets/shop.env";
          database.createLocally = true;
          nginx.enable = true;
        };
      }
    '';
    description = "Laravel Rust apps to run, keyed by name.";
  };

  config = mkIf (cfg.apps != { }) {
    assertions =
      let
        # The addresses a host binds to: localhost resolves to both loopback addresses.
        addresses =
          host:
          let
            h = lib.removePrefix "[" (lib.removeSuffix "]" host);
          in
          if h == "localhost" then
            [
              "127.0.0.1"
              "::1"
            ]
          else
            [ h ];
        isIPv6 = lib.hasInfix ":";
        # "::" also takes IPv4 (dual-stack), "0.0.0.0" every IPv4 address.
        overlap =
          a: b:
          a == b || a == "::" || b == "::" || (a == "0.0.0.0" && !isIPv6 b) || (b == "0.0.0.0" && !isIPv6 a);
        clash =
          a: b: a.port == b.port && lib.any (x: lib.any (overlap x) (addresses b.host)) (addresses a.host);
        apps = lib.mapAttrsToList (name: app: app // { inherit name; }) cfg.apps;
        clashes = lib.concatLists (
          lib.imap0 (
            i: a:
            map (b: "${a.name} (${a.host}:${toString a.port}) and ${b.name} (${b.host}:${toString b.port})") (
              lib.filter (clash a) (lib.drop (i + 1) apps)
            )
          ) apps
        );
      in
      [
        {
          assertion = clashes == [ ];
          message = "services.laravel-rust.apps: ${lib.concatStringsSep ", " clashes} listen on overlapping addresses; set a different `port` for each.";
        }
      ]
      ++ lib.mapAttrsToList (name: app: {
        assertion = !(app.environment ? APP_KEY);
        message = "services.laravel-rust.apps.${name}: APP_KEY would end up in the Nix store; put it in `environmentFile`.";
      }) cfg.apps;

    users.users = mapAttrs' (
      _: app:
      nameValuePair app.user {
        isSystemUser = true;
        inherit (app) group;
        home = app.dataDir;
      }
    ) cfg.apps;

    users.groups = mapAttrs' (_: app: nameValuePair app.group { }) cfg.apps;

    systemd = {
      tmpfiles.settings."10-laravel-rust" = mapAttrs' (
        _: app:
        nameValuePair app.dataDir {
          d = {
            inherit (app) user group;
            mode = "0750";
          };
        }
      ) cfg.apps;

      services = concatMapAttrs mkApp cfg.apps;
    };

    environment.systemPackages = lib.mapAttrsToList mkHelper cfg.apps;

    services.postgresql = mkMerge (
      lib.mapAttrsToList (
        _: app:
        mkIf app.database.createLocally {
          enable = true;
          ensureDatabases = [ app.user ];
          ensureUsers = [
            {
              name = app.user;
              ensureDBOwnership = true;
            }
          ];
        }
      ) cfg.apps
    );

    services.nginx = mkMerge (
      lib.mapAttrsToList (
        _: app:
        mkIf app.nginx.enable {
          enable = true;
          virtualHosts.${app.nginx.hostName}.locations."/" = {
            proxyPass = "http://${app.host}:${toString app.port}";
            recommendedProxySettings = true;
          };
        }
      ) cfg.apps
    );
  };
}
