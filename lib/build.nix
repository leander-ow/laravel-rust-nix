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
  # built-in values: nativeBuildInputs and buildInputs are appended, postBuild and
  # postInstall run after the built-in steps, meta and passthru are merged.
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
    "postBuild"
    "postInstall"
    "meta"
    "passthru"
  ];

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

    # laravel-rust pulls in aws-lc-sys (TLS). nixpkgs' cargo hook makes it link a
    # system AWS-LC, which it finds through pkg-config.
    buildInputs = [ aws-lc ] ++ args.buildInputs or [ ];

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

    passthru = {
      inherit awsLcSystemDir;
    }
    // args.passthru or { };

    meta = {
      mainProgram = binaryName;
    }
    // args.meta or { };
  }
  // extraArgs
)
