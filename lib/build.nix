# Builds a Laravel Rust app from source.
#
# Output layout:
#   $out/bin/<binary>            the app binary
#   $out/share/<pname>/public    static assets incl. the Vite build
#   $out/share/<pname>/resources views and other runtime resources
#   $out/share/<pname>/lang      translations, if the app has any
{
  lib,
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
  # Cargo.lock is required; Laravel Rust skeletons do not ship one.
  cargoLock ? {
    lockFile = src + "/Cargo.lock";
  },
  # Name of the binary, i.e. [package].name in Cargo.toml.
  binaryName ? pname,
  # Any other argument of rustPlatform.buildRustPackage. These are combined with the
  # built-in values: nativeBuildInputs and buildInputs are appended, preBuild,
  # postBuild and postInstall run after the built-in steps, meta and passthru are merged.
  ...
}@args:

let
  extraArgs = removeAttrs args [
    "pname"
    "version"
    "src"
    "npmDepsHash"
    "cargoLock"
    "binaryName"
    "nativeBuildInputs"
    "buildInputs"
    "preBuild"
    "postBuild"
    "postInstall"
    "meta"
    "passthru"
  ];

  # laravel-rust pulls in aws-lc-sys (TLS), which nixpkgs makes link a system AWS-LC.
  # The aws-lc setup hook points AWS_LC_SYS_SYSTEM_DIR at the dev output, which lacks
  # the libraries, so hand the crate one directory with headers and libraries.
  awsLcJoined = symlinkJoin {
    name = "aws-lc-joined";
    paths = [
      (lib.getDev aws-lc)
      (lib.getLib aws-lc)
    ];
  };
in
rustPlatform.buildRustPackage (
  {
    inherit
      pname
      version
      src
      cargoLock
      ;

    npmDeps = fetchNpmDeps {
      name = "${pname}-${version}-npm-deps";
      inherit src;
      hash = npmDepsHash;
    };

    nativeBuildInputs = [
      nodejs
      npmHooks.npmConfigHook
      pkg-config
    ]
    ++ args.nativeBuildInputs or [ ];

    buildInputs = [ aws-lc ] ++ args.buildInputs or [ ];

    preBuild = ''
      export AWS_LC_SYS_SYSTEM_DIR=${awsLcJoined}
    ''
    + args.preBuild or "";

    # The app's tests need a running PostgreSQL database.
    doCheck = false;

    postBuild = ''
      npm run build
    ''
    + args.postBuild or "";

    postInstall = ''
      share=$out/share/${pname}
      mkdir -p $share
      cp -r public resources $share/
      # New apps have no lang/ until they add a language.
      if [ -d lang ]; then
        cp -r lang $share/
      fi
    ''
    + args.postInstall or "";

    # Lets dev shells apply the same AWS-LC fix to local cargo builds.
    passthru = {
      awsLcSystemDir = awsLcJoined;
    }
    // args.passthru or { };

    meta = {
      mainProgram = binaryName;
    }
    // args.meta or { };
  }
  // extraArgs
)
