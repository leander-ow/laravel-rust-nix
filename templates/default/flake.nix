{
  description = "A Laravel Rust app";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    laravel-rust-nix = {
      url = "github:leander-ow/laravel-rust-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      laravel-rust-nix,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      cargo = (lib.importTOML "${self}/Cargo.toml").package;
    in
    {
      packages = forAllSystems (pkgs: {
        default = laravel-rust-nix.lib.buildLaravelRustApp pkgs {
          pname = cargo.name;
          inherit (cargo) version;
          src = self;
          # Run `nix build` and replace this with the hash from the error message.
          npmDepsHash = lib.fakeHash;
        };
      });

      # Import this on your server and set the app's remaining options under
      # services.laravel-rust.apps.<name>, the package name from Cargo.toml.
      nixosModules.default =
        { pkgs, ... }:
        {
          imports = [ laravel-rust-nix.nixosModules.default ];
          services.laravel-rust.apps.${cargo.name}.package =
            lib.mkDefault
              self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        };

      devShells = forAllSystems (
        pkgs:
        let
          app = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        in
        {
          default = pkgs.mkShell {
            inputsFrom = [ app ];
            # Like the package: aws-lc-sys links nixpkgs' AWS-LC instead of compiling
            # its own copy. inputsFrom takes the package's inputs, not its env.
            env.AWS_LC_SYS_USE_SYSTEM = "1";
            packages = [
              pkgs.rust-analyzer
              pkgs.clippy
              pkgs.rustfmt
            ];
          };
        }
      );
    };
}
