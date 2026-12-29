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
  rustPlatform,
  nodejs,
  npmHooks,
  fetchNpmDeps,
  aws-lc,
  pkg-config,
  symlinkJoin,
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
  # Cargo.lock is required; Laravel Rust skeletons do not ship one.
  cargoLock ? {
    lockFile = src + "/Cargo.lock";
  },
  # Name of the binary, i.e. [package].name in Cargo.toml.
  binaryName ? pname,
  # Any other argument of rustPlatform.buildRustPackage. These are combined with the
  # built-in values: nativeBuildInputs and buildInputs are appended, postInstall runs
  # after the built-in steps, meta and passthru are merged.
  ...
}@args:

let
  extraArgs = removeAttrs args [
    "pname"
    "version"
    "src"
    "npmDepsHash"
    "frontendSrc"
    "cargoLock"
    "binaryName"
    "nativeBuildInputs"
    "buildInputs"
    "postInstall"
    "meta"
    "passthru"
  ];

  # Paths of a Laravel Rust app that the Vite build does not read: Rust code, its
  # build files and data, and the app's own flake. The skeleton's
  # resources/css/app.css excludes src/ from Tailwind's class scan as well.
  notFrontend = [
    ".cargo"
    "Cargo.lock"
    "Cargo.toml"
    "build.rs"
    "database"
    "flake.lock"
    "flake.nix"
    "src"
    "storage"
    "target"
    "tests"
  ];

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
      lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.difference (
          if src ? _isLibCleanSourceWith then lib.fileset.fromSource src else root
        ) (lib.fileset.unions (map (path: lib.fileset.maybeMissing (root + "/${path}")) notFrontend));
      };

  frontendSource = if frontendSrc == null then defaultFrontendSrc else frontendSrc;

  # The Vite build in its own derivation, so changing only Rust code does not run it
  # again. Its output becomes public/build/ in the package.
  frontend = stdenv.mkDerivation {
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
    ];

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
  };

  # Headers and libraries in one directory, for AWS_LC_SYS_SYSTEM_DIR. Only kept for
  # dev shells created from an older template, which still export it.
  awsLcSystemDir =
    lib.warn
      "laravel-rust-nix: awsLcSystemDir is deprecated and will be removed; remove the AWS_LC_SYS_SYSTEM_DIR export from your dev shell, aws-lc-sys finds AWS-LC through pkg-config."
      (symlinkJoin {
        name = "aws-lc-joined";
        paths = [
          (lib.getDev aws-lc)
          (lib.getLib aws-lc)
        ];
      });
in
rustPlatform.buildRustPackage (
  {
    inherit
      pname
      version
      src
      cargoLock
      ;

    # The build does not need Node.js, but dev shells that take their inputs from
    # this package (`inputsFrom`) get it from here.
    nativeBuildInputs = [
      nodejs
      pkg-config
    ]
    ++ args.nativeBuildInputs or [ ];

    # laravel-rust pulls in aws-lc-sys (TLS). nixpkgs' cargo hook makes it link a
    # system AWS-LC, which it finds through pkg-config.
    buildInputs = [ aws-lc ] ++ args.buildInputs or [ ];

    # The app's tests need a running PostgreSQL database.
    doCheck = false;

    postInstall = ''
      share=$out/share/${pname}
      mkdir -p $share
      cp -r public resources $share/
      # A Vite build checked in with the source is replaced by the one built here.
      rm -rf $share/public/build
      cp -r ${frontend} $share/public/build
      # New apps have no lang/ until they add a language.
      if [ -d lang ]; then
        cp -r lang $share/
      fi
    ''
    + args.postInstall or "";

    passthru = {
      inherit awsLcSystemDir frontend;
      inherit (frontend) npmDeps;
    }
    // args.passthru or { };

    meta = {
      mainProgram = binaryName;
    }
    // args.meta or { };
  }
  // extraArgs
)
