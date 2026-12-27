# Builds a Laravel Rust skeleton from outside this repository, such as the latest
# upstream release, and checks that its binary accepts the commands the NixOS
# module runs. Not part of `checks`, because the source lives outside the flake;
# .github/workflows/upstream.yml runs it daily:
#
#   nix build --impure \
#     --expr 'import ./tests/upstream.nix (builtins.getFlake (toString ./.))' \
#     --argstr src /path/to/skeleton --argstr npmDepsHash sha256-...
#
# The flake comes from the caller, because the linters do not know getFlake.
# The skeleton needs a Cargo.lock (cargo generate-lockfile).
flake:
{ src, npmDepsHash }:

let
  pkgs = flake.inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
  source = builtins.path {
    path = src;
    name = "skeleton";
  };
  name = (fromTOML (builtins.readFile (source + "/Cargo.toml"))).package.name;
  app = flake.lib.buildLaravelRustApp pkgs {
    pname = name;
    version = "0-upstream";
    src = source;
    inherit npmDepsHash;
  };
in
# `--help` exits 2 for an unknown command or option, so this fails when the
# framework renames a command or option the module uses.
pkgs.runCommand "check-upstream-commands" { passthru = { inherit app; }; } ''
  check() {
    echo "checking: $*"
    ${pkgs.lib.getExe app} "$@" --help > /dev/null
  }
  check migrate --force --no-interaction
  check serve
  check queue:work
  check schedule:work
  touch $out
''
