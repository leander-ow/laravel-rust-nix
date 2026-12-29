# Checks that extra arguments of the build function extend the built-in ones
# instead of replacing them. Evaluates the derivation only: building it would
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
    meta.description = "extra meta";
    passthru.extra = true;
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
    "passthru keeps awsLcSystemDir" = app ? awsLcSystemDir;
    "passthru adds the extra attribute" = app.extra or false;
    # A change to these must not rebuild the frontend.
    "the frontend source leaves out src/" = !builtins.pathExists "${app.frontend.src}/src";
    "the frontend source leaves out Cargo.lock" = !builtins.pathExists "${app.frontend.src}/Cargo.lock";
    "the frontend source keeps resources/" = builtins.pathExists "${app.frontend.src}/resources";
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
in
assert lib.assertMsg (
  failed == [ ]
) "build function arguments: ${lib.concatStringsSep ", " failed}";
pkgs.runCommand "check-build-args" { } "touch $out"
