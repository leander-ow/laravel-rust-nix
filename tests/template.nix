# Evaluates the flake template against the example app: its package, dev shell
# and a NixOS system with its module. Building the package is left to the
# example check, which builds the same derivation apart from the name.
{
  self,
  nixpkgs,
  pkgs,
}:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  template = import ../templates/default/flake.nix;

  # Stands in for the app's flake: like a real one, it has _type and an outPath
  # string that refers to the store.
  app = template.outputs {
    self = app // {
      _type = "flake";
      outPath = "${../example}";
    };
    inherit nixpkgs;
    laravel-rust-nix = self;
  };

  server = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      app.nixosModules.default
      {
        services.laravel-rust.apps.laravel-rust-skeleton = {
          url = "https://example.com";
          environmentFile = "/run/secrets/app.env";
          database.createLocally = true;
          nginx.enable = true;
        };
        fileSystems."/" = {
          device = "/dev/vda";
          fsType = "ext4";
        };
        boot.loader.grub.device = "/dev/vda";
        system.stateVersion = "26.11";
      }
    ];
  };

  # The template passes `src = self`; Rust code must stay out of the Vite build.
  frontendSrc = app.packages.${system}.default.frontend.src;

  evaluated = map builtins.unsafeDiscardStringContext [
    app.packages.${system}.default.drvPath
    app.devShells.${system}.default.drvPath
    server.config.system.build.toplevel.drvPath
  ];
in
assert lib.assertMsg (
  !builtins.pathExists "${frontendSrc}/src" && builtins.pathExists "${frontendSrc}/resources"
) "template: the frontend source must leave out src/ and keep resources/";
assert lib.assertMsg (
  app.devShells.${system}.default.AWS_LC_SYS_USE_SYSTEM or null == "1"
) "template: the dev shell must set AWS_LC_SYS_USE_SYSTEM like the package";
pkgs.writeText "check-template" (builtins.concatStringsSep "\n" evaluated)
