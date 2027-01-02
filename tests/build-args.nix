# Checks that extra arguments of the build function extend the built-in ones
# instead of replacing them, also in the dependency build, and that rustToolchain
# replaces the toolchain. Evaluates the derivations only: building them would
# compile the example a second time.
{ self, pkgs }:

let
  inherit (pkgs) lib;

  app = self.lib.buildLaravelRustApp pkgs {
    pname = "build-args";
    version = "0.1.0";
    src = ../example;
    npmDepsHash = self.packages.${pkgs.stdenv.hostPlatform.system}.example.npmDeps.outputHash;
    binaryName = "laravel-rust-skeleton";
    nativeBuildInputs = [ pkgs.jq ];
    buildInputs = [ pkgs.zlib ];
    preBuild = "echo extra-pre-build";
    postBuild = "echo extra-post-build";
    postInstall = "echo extra-post-install";
    env.EXTRA_ENV = "1";
    meta.description = "extra meta";
    passthru.extra = true;
    frontendArgs = {
      nativeBuildInputs = [ pkgs.jq ];
      buildInputs = [ pkgs.zlib ];
      preBuild = "echo frontend-pre-build";
      env.FRONTEND_ENV = "1";
    };
  };

  # Any derivation stands in for a toolchain; this only checks that it is used.
  toolchain = pkgs.writeShellScriptBin "cargo" "";
  withToolchain = self.lib.buildLaravelRustApp pkgs {
    pname = "build-args-toolchain";
    version = "0.1.0";
    src = ../example;
    npmDepsHash = app.npmDeps.outputHash;
    binaryName = "laravel-rust-skeleton";
    rustToolchain = _: toolchain;
  };

  # Reuses the dependencies of the build above, like a variant of the same app.
  withArtifacts = self.lib.buildLaravelRustApp pkgs {
    pname = "build-args-artifacts";
    version = "0.1.0";
    src = ../example;
    npmDepsHash = app.npmDeps.outputHash;
    binaryName = "laravel-rust-skeleton";
    inherit (app) cargoArtifacts;
  };

  # Only its frontend source is looked at; the fixture has no Cargo.lock to build.
  workspace = self.lib.buildLaravelRustApp pkgs {
    pname = "build-args-workspace";
    version = "0.1.0";
    src = ./workspace;
    npmDepsHash = lib.fakeHash;
  };

  # mkDerivation swaps packages for their dev output, so compare by name.
  hasInput = drv: list: lib.elem (lib.getName drv) (map lib.getName list);
  contains = lib.hasInfix;

  checks = {
    "nativeBuildInputs keeps nodejs" = hasInput pkgs.nodejs app.nativeBuildInputs;
    "nativeBuildInputs adds the extra input" = hasInput pkgs.jq app.nativeBuildInputs;
    "buildInputs keeps aws-lc" = hasInput pkgs.aws-lc app.buildInputs;
    "buildInputs adds the extra input" = hasInput pkgs.zlib app.buildInputs;
    "preBuild adds the extra step" = contains "extra-pre-build" app.preBuild;
    "postBuild adds the extra step" = contains "extra-post-build" app.postBuild;
    "postInstall keeps the asset copy" = contains "cp -r public resources" app.postInstall;
    "postInstall keeps the Vite build" =
      contains (builtins.unsafeDiscardStringContext "${app.frontend}") (
        builtins.unsafeDiscardStringContext app.postInstall
      );
    "postInstall adds the extra step" = contains "extra-post-install" app.postInstall;
    "meta keeps mainProgram" = app.meta.mainProgram or null == "laravel-rust-skeleton";
    "meta adds the extra attribute" = app.meta.description or null == "extra meta";
    "env keeps AWS_LC_SYS_USE_SYSTEM" = app.AWS_LC_SYS_USE_SYSTEM or null == "1";
    "env adds the extra variable" = app.EXTRA_ENV or null == "1";
    "the dependency build gets the extra input" = hasInput pkgs.zlib app.cargoArtifacts.buildInputs;
    "the dependency build gets the extra variable" = app.cargoArtifacts.EXTRA_ENV or null == "1";
    "passthru keeps cargoArtifacts" = app ? cargoArtifacts;
    "cargoArtifacts from the caller replace the dependency build" =
      withArtifacts.cargoArtifacts == app.cargoArtifacts;
    "passthru adds the extra attribute" = app.extra or false;
    "rustToolchain replaces cargo" = hasInput toolchain withToolchain.nativeBuildInputs;
    "rustToolchain replaces cargo in the dependency build" =
      hasInput toolchain withToolchain.cargoArtifacts.nativeBuildInputs;
    "frontendArgs keep nodejs" = hasInput pkgs.nodejs app.frontend.nativeBuildInputs;
    "frontendArgs keep the npm config hook" =
      hasInput pkgs.npmHooks.npmConfigHook app.frontend.nativeBuildInputs;
    "frontendArgs add the extra native input" = hasInput pkgs.jq app.frontend.nativeBuildInputs;
    "frontendArgs add the extra input" = hasInput pkgs.zlib app.frontend.buildInputs;
    "frontendArgs add the hook" = contains "frontend-pre-build" app.frontend.preBuild;
    "frontendArgs add the variable" = app.frontend.FRONTEND_ENV or null == "1";
    "frontendArgs keep npm run build" = contains "npm run build" app.frontend.buildPhase;
    "frontendArgs do not change the npm dependencies" =
      app.frontend.npmDeps.outputHash
      == self.packages.${pkgs.stdenv.hostPlatform.system}.example.npmDeps.outputHash;
    "frontendArgs do not reach the Rust build" = !(app ? FRONTEND_ENV || app ? frontendArgs);
    "extra arguments do not reach the frontend" = !(app.frontend ? EXTRA_ENV);
    # A change to these must not rebuild the frontend.
    "the frontend source leaves out src/" = !builtins.pathExists "${app.frontend.src}/src";
    "the frontend source leaves out Cargo.lock" = !builtins.pathExists "${app.frontend.src}/Cargo.lock";
    "the frontend source keeps resources/" = builtins.pathExists "${app.frontend.src}/resources";
    "the frontend source leaves out Rust code in crates/" =
      !builtins.pathExists "${workspace.frontend.src}/crates/ui/src/lib.rs";
    "the frontend source leaves out build.rs in crates/" =
      !builtins.pathExists "${workspace.frontend.src}/crates/ui/build.rs";
    "the frontend source leaves out Cargo.toml in crates/" =
      !builtins.pathExists "${workspace.frontend.src}/crates/ui/Cargo.toml";
    "the frontend source leaves out the workspace Cargo.toml" =
      !builtins.pathExists "${workspace.frontend.src}/Cargo.toml";
    "the frontend source keeps other files in crates/" =
      builtins.pathExists "${workspace.frontend.src}/crates/ui/assets/logo.svg";
    "the frontend source keeps package.json" =
      builtins.pathExists "${workspace.frontend.src}/package.json";
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
in
assert lib.assertMsg (
  failed == [ ]
) "build function arguments: ${lib.concatStringsSep ", " failed}";
pkgs.runCommand "check-build-args" { } "touch $out"
