# Evaluates the flake template against the example app: its package, dev shell
# and a NixOS system with its module. Building the package is left to the
# example check, which builds the same derivation apart from the name.
{
  self,
  nixpkgs,
  pkgs,
}:

let
  inherit (pkgs.stdenv.hostPlatform) system;

  template = import ../templates/default/flake.nix;

  app = template.outputs {
    self = app // {
      outPath = ../example;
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

  evaluated = map builtins.unsafeDiscardStringContext [
    app.packages.${system}.default.drvPath
    app.devShells.${system}.default.drvPath
    server.config.system.build.toplevel.drvPath
  ];
in
pkgs.writeText "check-template" (builtins.concatStringsSep "\n" evaluated)
