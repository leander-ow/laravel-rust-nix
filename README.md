# laravel-rust-nix

Build [Laravel Rust](https://laravel.com/rust/docs) apps with Nix and run them
on NixOS. The NixOS module runs every process the
[deployment docs](https://laravel.com/rust/docs/deployment) list: the web
server, migrations before each deploy, queue workers and the scheduler.

Laravel Rust is in public beta, and so is this project. It is tested on
nixos-unstable and NixOS 26.11.

## Quick start

### 1. Package the app

In the repository of your app, add the flake template. If the repository
already has a `flake.nix`, see [Existing flake](#existing-flake) instead.

```sh
nix flake init -t github:leander-ow/laravel-rust-nix
```

It adds a `flake.nix` that reads name and version from `Cargo.toml` and
provides the app as `packages.default`, a dev shell and a NixOS module. Then:

1. Laravel Rust skeletons ship no `Cargo.lock`. Create one with
   `cargo generate-lockfile`.
2. `git add flake.nix Cargo.lock`, because flakes only see tracked files.
3. Run `nix build`. It fails once with the hash of the npm dependencies. Put
   that hash in `npmDepsHash` in `flake.nix` and build again.

### 2. Run it on a server

Add the app's flake as an input of your server's flake, then:

```nix
{ inputs, ... }:
{
  imports = [ inputs.shop.nixosModules.default ];
  services.laravel-rust.apps.shop = {
    url = "https://shop.example.com";
    environmentFile = "/run/secrets/shop.env";
    database.createLocally = true;
    nginx.enable = true;
  };
}
```

The app name, here `shop`, is the package name from `Cargo.toml`. The
environment file holds the secrets and must exist before the app starts:

```sh
echo "APP_KEY=base64:$(head -c 32 /dev/urandom | base64)" > /run/secrets/shop.env
```

Use [sops-nix](https://github.com/Mic92/sops-nix) or
[agenix](https://github.com/ryantm/agenix) to manage it declaratively.

After `nixos-rebuild switch`, the app runs as the user `laravel-shop` with a
local PostgreSQL database, and nginx serves it on `shop.example.com`. For
HTTPS, enable ACME on the virtual host:

```nix
{
  services.nginx.virtualHosts."shop.example.com" = {
    enableACME = true;
    forceSSL = true;
  };
  security.acme = {
    acceptTerms = true;
    defaults.email = "admin@example.com";
  };
}
```

Behind nginx, the app must trust the proxy. Otherwise Laravel ignores the
`X-Forwarded-*` headers nginx sends: every request seems to come from
127.0.0.1, so IP-based rate limits apply to all visitors together, and
generated URLs start with `http://` even with HTTPS. In `src/app.rs`:

```rust
.with_middleware(|middleware, _| {
    middleware.trust_proxies(["127.0.0.1"]);
})
```

## Existing flake

A repository that already has a `flake.nix` takes the pieces of the template it
needs. First the input:

```nix
{
  inputs.laravel-rust-nix = {
    url = "github:leander-ow/laravel-rust-nix";
    inputs.nixpkgs.follows = "nixpkgs";
  };
}
```

`follows` matters here: the build function uses the `pkgs` you pass it, but
without `follows` the lock file holds a second nixpkgs for this flake's own
inputs, and `nix flake update` updates the two separately.

The package goes next to your other packages for a system, with `pkgs` being
nixpkgs for that system:

```nix
{
  # … your other packages
  default = laravel-rust-nix.lib.buildLaravelRustApp pkgs {
    pname = "shop";
    version = "0.1.0";
    src = ./.;
    npmDepsHash = "sha256-…";
  };
}
```

If the app lives in a subdirectory, pass it as a path, `src = ./shop;`, not as
a string such as `"${self}/shop"`: the build function can only leave Rust code
out of the Vite build's source for paths, so with a string every Rust change
runs `npm run build` again. `Cargo.lock` and `package-lock.json` must be
tracked by git, like the rest of the source.

The NixOS module, so the server only imports one module and the package comes
with it:

```nix
{
  nixosModules.default =
    { pkgs, ... }:
    {
      imports = [ laravel-rust-nix.nixosModules.default ];
      services.laravel-rust.apps.shop.package = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
    };
}
```

An existing dev shell needs the package's build inputs and the variable that
makes `aws-lc-sys` link nixpkgs' AWS-LC. `inputsFrom` takes the inputs but not
the environment, so set it yourself; without it, the first `cargo build` in the
shell compiles AWS-LC from source:

```nix
pkgs.mkShell {
  inputsFrom = [ self.packages.${pkgs.stdenv.hostPlatform.system}.default ];
  env.AWS_LC_SYS_USE_SYSTEM = "1";
  # … your own packages
}
```

## How it works

Each app `<name>` gets these systemd units:

| Unit                            | Purpose                                                       |
| ------------------------------- | ------------------------------------------------------------- |
| `laravel-rust-<name>-setup`     | Links the package into the data directory and runs `migrate`. |
| `laravel-rust-<name>`           | The web server. Restarts on crash, drains requests on stop.   |
| `laravel-rust-<name>-queue-<n>` | Queue workers, one unit each.                                 |
| `laravel-rust-<name>-scheduler` | `schedule:work`: starts `schedule:run` every minute.          |

The web server, the workers and the scheduler start only after the migrations
succeeded. If the migrations fail, for example because the database is not
reachable yet at boot, the app stays down and the setup unit tries again,
first after 2 seconds and then at growing intervals of up to a minute. Once the
migrations succeed, the app starts without manual steps. A deploy does not wait
for these retries: `nixos-rebuild switch` reports the failed setup unit and
returns.

The app runs in its data directory, `/var/lib/laravel-rust/<name>` by default.
`storage/` lives there and survives deploys; `public/`, `resources/` and, for
a translated app, `lang/` are links into the package. The data directory is
the only place the app can write to: the units run with systemd hardening, and
each app has its own user.

Logs go to the journal: `journalctl -u laravel-rust-shop`.

### Deploys and rollbacks

`nixos-rebuild switch` with a new app version runs the migrations again and
restarts the web server and the workers. Apps whose package did not change
keep running.

The scheduler restarts as well. It waits up to 30 seconds for running
scheduled tasks, then systemd stops it and the tasks are cut off. As the
[scheduling docs](https://laravel.com/rust/docs/scheduling) recommend, run
longer work as a queued job: a stopping queue worker lets its jobs finish, for
up to `queue.stopTimeout`.

Rolling back to an older generation starts the old binary without extra
steps. Migrations are not reverted: the old binary runs against the newer
schema. Laravel Rust ignores migrations it does not know, so this works as
long as your migrations stay backwards compatible. Otherwise, revert them by
hand before rolling back.

### Running app commands

The module installs a helper per app that runs a command as the app user with
the app's environment and secrets:

```sh
sudo laravel-rust-shop migrate:status
```

### Several apps

Apps under `services.laravel-rust.apps` are independent of each other. Give
each one its own `port`. The module rejects two apps whose addresses overlap on
the same port, such as `0.0.0.0` and `127.0.0.1`, or `localhost` and
`127.0.0.1`. It does not check other services on the machine.

## Options

All options live under `services.laravel-rust.apps.<name>`.

| Option                   | Default                          | Description                                                                                                                                 |
| ------------------------ | -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `package`                | required                         | The app package, built with `lib.buildLaravelRustApp`. The template's NixOS module sets it.                                                 |
| `url`                    | required                         | Public URL (`APP_URL`). In production, Laravel only answers requests for this host and its subdomains.                                      |
| `user`                   | `"laravel-<name>"`               | System user the app runs as, created by the module.                                                                                         |
| `group`                  | same as `user`                   | Group the app runs as, created by the module.                                                                                               |
| `dataDir`                | `"/var/lib/laravel-rust/<name>"` | Working directory (`APP_BASE_PATH`) with the persistent `storage/`.                                                                         |
| `host`                   | `"127.0.0.1"`                    | Listen address (`SERVER_HOST`).                                                                                                             |
| `port`                   | `8000`                           | Listen port (`SERVER_PORT`).                                                                                                                |
| `environment`            | `{ }`                            | Environment variables for all processes. They end up in the Nix store, so keep secrets out.                                                 |
| `environmentFile`        | `null`                           | File with secrets such as `APP_KEY`, one `NAME=value` per line, read at runtime. Pass it as a string to keep the file out of the Nix store. |
| `queue.workers`          | `1`                              | Number of `queue:work` processes. `0` runs none.                                                                                            |
| `queue.extraArgs`        | `[ ]`                            | Extra arguments for `queue:work`, e.g. `[ "--queue" "high,default" ]`.                                                                      |
| `queue.stopTimeout`      | `150`                            | Seconds a worker may take to stop on a deploy while running jobs finish. Keep it above twice the longest job timeout (60 s by default).     |
| `scheduler.enable`       | `true`                           | Whether to run `schedule:run` every minute.                                                                                                 |
| `database.createLocally` | `false`                          | Create a local PostgreSQL database and user named after `user`. The app connects over the Unix socket without a password.                   |
| `nginx.enable`           | `false`                          | Add an nginx virtual host that proxies to the app. The app must trust it, see [Quick start](#2-run-it-on-a-server).                         |
| `nginx.hostName`         | host part of `url`               | Name of the virtual host. Further settings go in `services.nginx.virtualHosts.<hostName>`.                                                  |

The module sets `APP_ENV=production`, `APP_DEBUG=false` and
`LOG_CHANNEL=stderr`. Values in `environment` take precedence.

## Build function

Without the template, call the build function directly:

```nix
laravel-rust-nix.lib.buildLaravelRustApp pkgs {
  pname = "shop";
  version = "0.1.0";
  src = ./.;
  npmDepsHash = "sha256-…";
}
```

| Argument        | Description                                                                     |
| --------------- | ------------------------------------------------------------------------------- |
| `pname`         | Package name.                                                                   |
| `version`       | Package version.                                                                |
| `src`           | App source with `Cargo.toml`, `Cargo.lock` and `package-lock.json`.             |
| `npmDepsHash`   | Hash of the npm dependencies.                                                   |
| `frontendSrc`   | Source of the Vite build; defaults to `src` without Rust code.                  |
| `frontendArgs`  | Extra arguments for the Vite build, see [Frontend build](#frontend-build).      |
| `binaryName`    | Name of the binary if it differs from `pname`.                                  |
| `rustToolchain` | Toolchain to build with instead of nixpkgs' `rustc`, see below.                 |
| `auditable`     | Embed the dependency tree in the binary with `cargo-auditable`; `true` default. |

The Rust build uses [crane](https://crane.dev): the dependencies compile in a
derivation of their own, `passthru.cargoArtifacts`, which is reused as long as
`Cargo.toml` and `Cargo.lock` stay the same. Unlike crane's default, it runs
only `cargo build`, not `cargo check`. To reuse it for `craneLib.cargoClippy`
without checking the dependencies again, pass
`cargoCheckCommand = "cargoWithProfile check";`. A variant of the same app,
with the same `Cargo.lock`, can pass `cargoArtifacts` from another build to
compile only its own code. Other arguments are passed on to
`craneLib.buildPackage`, and those that affect how dependencies compile, such
as `cargoExtraArgs`, to the dependency build as well. They add to the built-in
values instead of replacing them: `nativeBuildInputs` and `buildInputs` are
appended, `env` is merged, `postInstall` runs after the built-in steps, and
`meta` and `passthru` are merged.

The build links the AWS-LC library from nixpkgs and fails if `aws-lc-sys`
compiles its own copy instead.

The build needs no network or database access. The app's tests are not run,
because they need a database. `npm run build` runs in a derivation of its own,
`passthru.frontend`, so a change to Rust code alone does not run it again. Its
source leaves out every `*.rs`, `Cargo.toml` and `Cargo.lock` in the tree, also
those of workspace crates under `crates/` or similar, and the top-level paths
`src/`, `database/`, `tests/`, `storage/`, `target/`, `.cargo/`,
`rust-toolchain.toml`, `flake.nix` and `flake.lock`. Other files in a crate's
directory stay in. If Tailwind scans Rust code for class names in your app, pass
`frontendSrc = src;`.

The package contains the binary in `bin/` and `public/`, `resources/` and, if
the app has translations, `lang/` in `share/<pname>/`.

### Rust toolchain

By default, the app builds with the `rustc` and `cargo` nixpkgs ships. An app
that pins its toolchain in `rust-toolchain.toml`, for example because it needs a
newer `rust-version` than nixpkgs has, passes its own, for example from
[rust-overlay](https://github.com/oxalica/rust-overlay):

```nix
laravel-rust-nix.lib.buildLaravelRustApp pkgs {
  # …
  rustToolchain = p: p.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;
}
```

`pkgs` needs the overlay applied. `rustToolchain` takes a derivation or, as
here, a function from `pkgs` to one; the function form also works when cross
compiling. Only the nixpkgs toolchain is tested. `passthru.craneLib` is crane
with the chosen toolchain, for a dev shell with the same toolchain.

The toolchain builds the Rust package only. The Vite build in
`passthru.frontend` does not see it; a crate the frontend imports is built in a
derivation of its own, see below.

### Frontend build

`frontendArgs` go to the `stdenv.mkDerivation` of the Vite build, the same way
other arguments go to the Rust build: `nativeBuildInputs` and `buildInputs` are
appended, `env` is merged, and hooks such as `preBuild` and phases are passed
on. `src` and `npmDeps` come from `frontendSrc` and `npmDepsHash`.

```nix
laravel-rust-nix.lib.buildLaravelRustApp pkgs {
  # …
  frontendArgs = {
    env.VITE_SENTRY_RELEASE = "0.1.0";
    preBuild = "npm run generate:icons";
  };
}
```

A crate that the frontend imports as WebAssembly builds in a derivation of its
own, so the Vite build needs neither Rust sources nor vendored crates.
`passthru.craneLib` has the app's toolchain; nixpkgs' `rustc` includes the
`wasm32-unknown-unknown` target and links it with `lld`. A toolchain from
rust-overlay needs that target added.

```nix
let
  shop = laravel-rust-nix.lib.buildLaravelRustApp pkgs {
    # …
    frontendArgs.preBuild = ''
      mkdir -p resources/js/wasm
      cp ${calc}/lib/calc.wasm resources/js/wasm/
    '';
  };

  # wasm/ is a crate with crate-type = ["cdylib"] and its own Cargo.lock.
  calc = shop.craneLib.buildPackage {
    src = shop.craneLib.cleanCargoSource ./wasm;
    CARGO_BUILD_TARGET = "wasm32-unknown-unknown";
    nativeBuildInputs = [ pkgs.lld ];
    doCheck = false;
  };
in
shop
```

The frontend then imports it, for example with
`import init from './wasm/calc.wasm?init';`. A crate that uses `wasm-bindgen`
also runs `wasm-bindgen` on the output, with `wasm-bindgen-cli` in the version
of its `Cargo.lock`. The default frontend source leaves out the crate's Rust
files, so a change to them reaches the Vite build only through `calc`.

## Not covered

- Self-hosting Laravel Reverb.
- Several servers sharing one database.
- Zero-downtime deploys: a deploy restarts the app.
- Reverting migrations on a NixOS rollback.
- MySQL and SQLite are not tested; PostgreSQL is.
- Inertia server-side rendering: the build runs `npm run build`, not
  `npm run build:ssr`, and no unit runs the SSR server
  ([#4](https://github.com/leander-ow/laravel-rust-nix/issues/4)).

## License

[MIT](LICENSE)
