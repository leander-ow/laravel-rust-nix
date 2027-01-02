# Builds a Laravel Rust app from source.
#
# Output layout:
#   $out/bin/<binary>            the app binary
#   $out/share/<pname>/public    static assets incl. the Vite build
#   $out/share/<pname>/resources views and other runtime resources
#   $out/share/<pname>/lang      translations, if the app has any
{
  lib,
  stdenv,
  craneLib,
  nodejs,
  npmHooks,
  fetchNpmDeps,
  aws-lc,
  pkg-config,
  cargo-auditable,
}:

{
  pname,
  version,
  src,
  # Hash of the npm dependencies (package-lock.json); see prefetch-npm-deps.
  npmDepsHash,
  # Source of the Vite build. Defaults to src without the paths the Vite build does
  # not read, so a change there does not rebuild the frontend.
  frontendSrc ? null,
  # Arguments for the Vite build's stdenv.mkDerivation, e.g. build inputs, env or a
  # preBuild that puts generated files in place. nativeBuildInputs and buildInputs
  # are appended and env is merged; anything else, phases included, is passed on.
  # src and npmDeps come from frontendSrc and npmDepsHash.
  frontendArgs ? { },
  # Name of the binary, i.e. [package].name in Cargo.toml.
  binaryName ? pname,
  # Rust toolchain to build with instead of nixpkgs' rustc and cargo, e.g. from
  # rust-overlay or fenix. Either a derivation or a function from pkgs to one, as
  # craneLib.overrideToolchain takes it.
  rustToolchain ? null,
  # Embed the dependency tree in the binary with cargo-auditable, like nixpkgs does.
  auditable ? !cargo-auditable.meta.broken,
  # Any other argument of craneLib.buildPackage. These are combined with the built-in
  # values: nativeBuildInputs and buildInputs are appended, env is merged, postInstall
  # runs after the built-in steps, meta and passthru are merged. Arguments that
  # affect how dependencies compile, such as cargoExtraArgs, apply to the dependency
  # build as well.
  ...
}@args:

let
  crane = if rustToolchain == null then craneLib else craneLib.overrideToolchain rustToolchain;

  extraArgs = removeAttrs args [
    "pname"
    "version"
    "src"
    "npmDepsHash"
    "frontendSrc"
    "frontendArgs"
    "binaryName"
    "rustToolchain"
    "auditable"
    "nativeBuildInputs"
    "buildInputs"
    "env"
    "postInstall"
    "meta"
    "passthru"
    "cargoArtifacts"
  ];

  # Top-level paths of a Laravel Rust app that the Vite build does not read: Rust
  # code, its build files and data, and the app's own flake. The skeleton's
  # resources/css/app.css excludes src/ from Tailwind's class scan as well.
  notFrontend = [
    ".cargo"
    "database"
    "flake.lock"
    "flake.nix"
    "rust-toolchain"
    "rust-toolchain.toml"
    "src"
    "storage"
    "target"
    "tests"
  ];

  # Rust sources and manifests anywhere in the tree, such as the crates of a
  # workspace under crates/, and build.rs and Cargo.toml at the top.
  rustFiles = lib.fileset.fileFilter (
    file: file.hasExt "rs" || file.name == "Cargo.toml" || file.name == "Cargo.lock"
  );

  # Only sources that are already on disk can be filtered: a path, a lib.cleanSource
  # result or a flake such as `self`. Others are used as they are.
  root =
    if lib.isPath src then
      src
    else if src ? _isLibCleanSourceWith then
      src.origSrc
    else if src._type or null == "flake" then
      /. + builtins.unsafeDiscardStringContext src.outPath
    else
      null;

  defaultFrontendSrc =
    if root == null then
      src
    else
      let
        all = if src ? _isLibCleanSourceWith then lib.fileset.fromSource src else root;
        topLevel = map (path: lib.fileset.maybeMissing (root + "/${path}")) notFrontend;
      in
      lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.difference all (lib.fileset.unions ([ (rustFiles root) ] ++ topLevel));
      };

  frontendSource = if frontendSrc == null then defaultFrontendSrc else frontendSrc;

  # The Vite build in its own derivation, so changing only Rust code does not run it
  # again. Its output becomes public/build/ in the package.
  frontend = stdenv.mkDerivation (
    {
      buildPhase = ''
        runHook preBuild
        npm run build
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        cp -r public/build $out
        runHook postInstall
      '';
    }
    // removeAttrs frontendArgs [
      "nativeBuildInputs"
      "buildInputs"
      "env"
    ]
    // {
      pname = "${pname}-frontend";
      inherit version;
      src = frontendSource;

      npmDeps = fetchNpmDeps {
        name = "${pname}-${version}-npm-deps";
        src = frontendSource;
        hash = npmDepsHash;
      };

      nativeBuildInputs = [
        nodejs
        npmHooks.npmConfigHook
      ]
      ++ frontendArgs.nativeBuildInputs or [ ];
      buildInputs = frontendArgs.buildInputs or [ ];
      env = frontendArgs.env or { };
    }
  );

  # Shared by the dependency build and the app build. They must agree on everything
  # that affects how dependencies compile, or cargo rebuilds them in the app build.
  commonArgs = {
    inherit pname version src;
    strictDeps = true;

    # The build does not need Node.js, but dev shells that take their inputs from
    # this package (`inputsFrom`) get it from here.
    nativeBuildInputs = [
      nodejs
      pkg-config
    ]
    ++ args.nativeBuildInputs or [ ];

    # laravel-rust pulls in aws-lc-sys (TLS). It links the system AWS-LC, which it
    # finds through pkg-config, instead of compiling its own copy.
    buildInputs = [ aws-lc ] ++ args.buildInputs or [ ];

    env = {
      AWS_LC_SYS_USE_SYSTEM = "1";
    }
    // args.env or { };

    # The app's tests need a running PostgreSQL database.
    doCheck = false;
  }
  // extraArgs;

  # The compiled dependencies, reused as long as Cargo.toml and Cargo.lock do not
  # change. crane runs `cargo check` before `cargo build` here, for derivations such
  # as cargoClippy that reuse the artifacts. The app build only needs `cargo build`,
  # so skip it unless the caller sets cargoCheckCommand. A caller can pass the
  # cargoArtifacts of another build of the same Cargo.lock instead.
  cargoArtifacts =
    args.cargoArtifacts or (crane.buildDepsOnly (
      {
        cargoCheckCommand = "true";
      }
      // commonArgs
    ));
in
crane.buildPackage (
  commonArgs
  // {
    inherit cargoArtifacts;

    # cargo-auditable only wraps the compilation of the app's own crates, so the
    # dependencies from cargoArtifacts stay valid.
    nativeBuildInputs = commonArgs.nativeBuildInputs ++ lib.optional auditable cargo-auditable;
    env = commonArgs.env // lib.optionalAttrs auditable { CARGO_AUDITABLE_IGNORE_UNSUPPORTED = "1"; };
    # Like crane's cargoWithProfile, which puts the profile after the first argument.
    cargoBuildCommand =
      args.cargoBuildCommand or (
        if auditable then
          "cargo auditable build \${CARGO_PROFILE:+--profile $CARGO_PROFILE}"
        else
          "cargoWithProfile build"
      );

    postInstall = ''
      share=$out/share/${pname}
      mkdir -p $share
      cp -r public resources $share/
      # A Vite build checked in with the source is replaced by the one built here.
      rm -rf $share/public/build
      # Writable, because crane's fixup rewrites references to the toolchain in $out.
      cp -r --no-preserve=mode ${frontend} $share/public/build
      # New apps have no lang/ until they add a language.
      if [ -d lang ]; then
        cp -r lang $share/
      fi
    ''
    + args.postInstall or "";

    # aws-lc-sys falls back to compiling its own AWS-LC when it cannot use the
    # system one. Fail instead of shipping a copy that nixpkgs does not update.
    doInstallCheck = args.doInstallCheck or true;
    installCheckPhase =
      args.installCheckPhase or ''
        runHook preInstallCheck
        if ! $READELF -d $out/bin/${binaryName} | grep -q 'libcrypto-awslc'; then
          echo "error: $out/bin/${binaryName} does not link the system AWS-LC (libcrypto-awslc)." >&2
          echo "aws-lc-sys probably compiled its own copy; check AWS_LC_SYS_USE_SYSTEM." >&2
          exit 1
        fi
        runHook postInstallCheck
      '';

    passthru = {
      inherit frontend cargoArtifacts;
      inherit (frontend) npmDeps;
      craneLib = crane;
    }
    // args.passthru or { };

    meta = {
      mainProgram = binaryName;
    }
    // args.meta or { };
  }
)
