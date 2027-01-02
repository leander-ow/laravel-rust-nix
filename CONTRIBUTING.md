# Contributing

## Development shell

`nix develop` provides the tools to work on the flake and the example app:
`nixd`, `treefmt`, `statix`, `deadnix`, `cargo`, `rustc`, `rust-analyzer`,
`clippy`, `rustfmt` and `nodejs`. It contains no editor, so it works with any
setup.

## Formatting

`nix fmt` runs the formatters and linters nixpkgs uses, configured in
`treefmt.nix`: `nixfmt`, `nixf-diagnose`, `yamlfmt`, `actionlint`, `zizmor`,
`editorconfig-checker`, `keep-sorted` and `nixfmt` for Nix code in Markdown.
It also runs `rustfmt` on the example app; the rest of `example/` is the
vendored Laravel skeleton with its own tooling. `nix flake check` fails on
anything `nix fmt` would change, and on findings from `statix` and `deadnix`.
It runs in CI on every pull request.

## Workflow

Changes for a release collect on `release/<version>`: pull requests go against
that branch and are merged with rebase. When the release is ready, a pull request
merges the release branch into `main` with a merge commit named after the
version, and the version is tagged there. `main` is protected: changes reach it
only through a pull request, and the `unstable` and `stable` CI jobs must pass.

CI pushes everything it builds to the public Cachix cache `laravel-rust-nix`,
including the results of the checks. A check whose inputs did not change is
downloaded instead of run again, so a pull request that only touches the README
runs no VM test. To run one again anyway, for example to rule out a flaky
result, use `nix build --rebuild .#checks.x86_64-linux.vm-basic`. Locally, the
cache is used only if you add it yourself:

```sh
cachix use laravel-rust-nix
```

## The example app

`example/` is the Laravel Rust skeleton with a few additions for the VM tests.
When laravel/rust publishes a release, `.github/workflows/sync-skeleton.yml`
opens a pull request against the open release branch that takes over every file
still matching an earlier skeleton version; files changed here are listed in it
for a manual merge. It updates `Cargo.lock` only as far as the new `Cargo.toml`
requires.

So the lock files only move with the skeleton. The daily
`.github/workflows/upstream.yml` builds the latest skeleton with fresh
dependencies, but runs no VM test. Before a release, update the example's crates
in the dev shell and let the pull request run the VM tests with them:

```sh
cargo update --manifest-path example/Cargo.toml
```

## Personal editor setup

Editor extensions are personal and do not belong in this flake: its inputs end
up in the lock file of everyone who uses the module. Keep them in an untracked
flake that extends the project shell instead:

```nix
# .dev/flake.nix
{
  # Absolute path to your checkout; relative paths resolve inside the store.
  inputs.project.url = "path:/home/you/src/laravel-rust-nix";
  inputs.nixpkgs.follows = "project/nixpkgs";

  outputs =
    { project, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        inputsFrom = [ project.devShells.${system}.default ];
        packages = [
          (pkgs.vscode-with-extensions.override {
            vscode = pkgs.vscodium;
            vscodeExtensions = with pkgs.vscode-extensions; [ jnoortheen.nix-ide ];
          })
        ];
      };
    };
}
```

Add `.dev/` and `.envrc` to `.git/info/exclude`, then enter the shell with
`nix develop path:./.dev` or, with direnv, `use flake path:./.dev` in `.envrc`.
The `path:` prefix is required: without it Nix only sees files tracked by git.
After changing the project flake, update the pin with
`nix flake update project --flake path:./.dev`.
