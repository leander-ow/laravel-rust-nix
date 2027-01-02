{
  description = "NixOS module and build function for Laravel Rust apps";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Pinned to a release; crane has no inputs of its own.
    crane.url = "github:ipetkov/crane/v0.24.0";
  };

  outputs =
    {
      self,
      nixpkgs,
      crane,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      treefmt = pkgs: pkgs.treefmt.withConfig ./treefmt.nix;
    in
    {
      lib.buildLaravelRustApp = pkgs: pkgs.callPackage ./lib/build.nix { craneLib = crane.mkLib pkgs; };

      nixosModules.default = ./modules;

      templates.default = {
        path = ./templates/default;
        description = "A Laravel Rust app with a package, a dev shell and a NixOS module";
        welcomeText = builtins.readFile ./templates/welcome.md;
      };

      packages = forAllSystems (pkgs: {
        example = self.lib.buildLaravelRustApp pkgs {
          pname = "laravel-rust-skeleton";
          version = "0.1.0";
          src = ./example;
          npmDepsHash = "sha256-JtBpXmL87Mqqdglux7AecYLAt3IvT+r+didD2+UFZNc=";
        };
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.example;
      });

      # Editor-neutral tooling only; personal editor setups extend this shell
      # from an untracked flake (see CONTRIBUTING.md).
      devShells = forAllSystems (
        pkgs:
        let
          example = self.packages.${pkgs.stdenv.hostPlatform.system}.example;
        in
        {
          default = pkgs.mkShell {
            # cargo, rustc, nodejs, pkg-config and aws-lc from the build
            inputsFrom = [ example ];
            # Like the package: aws-lc-sys links nixpkgs' AWS-LC instead of compiling
            # its own copy. inputsFrom takes the package's inputs, not its env.
            env.AWS_LC_SYS_USE_SYSTEM = "1";
            packages = [
              pkgs.nixd
              pkgs.nixfmt
              (treefmt pkgs)
              pkgs.statix
              pkgs.deadnix
              pkgs.rust-analyzer
              pkgs.clippy
              pkgs.rustfmt
            ];
          };
        }
      );

      # `nix fmt`: the formatters and linters nixpkgs uses, see treefmt.nix
      formatter = forAllSystems treefmt;

      checks = forAllSystems (pkgs: {
        # nix flake check only evaluates packages; this builds one.
        example = self.packages.${pkgs.stdenv.hostPlatform.system}.example;

        vm-basic = import ./tests/basic.nix { inherit self pkgs; };

        vm-https = import ./tests/https.nix { inherit self pkgs; };

        template = import ./tests/template.nix { inherit self nixpkgs pkgs; };

        port-check = import ./tests/port-check.nix { inherit self nixpkgs pkgs; };

        build-args = import ./tests/build-args.nix { inherit self pkgs; };

        formatting = (treefmt pkgs).check self;

        lint =
          pkgs.runCommand "check-lint"
            {
              nativeBuildInputs = [
                pkgs.statix
                pkgs.deadnix
              ];
            }
            ''
              cd ${self}
              statix check .
              deadnix --fail .
              touch $out
            '';
      });
    };
}
