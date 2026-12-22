# treefmt configuration for `nix fmt` and `checks.formatting`, based on the one
# nixpkgs uses (ci/treefmt.nix). example/ is the vendored Laravel skeleton with
# its own tooling; only its Rust code is checked here.
{ lib, pkgs, ... }:

let
  skipExample = {
    excludes = [ "example/*" ];
  };
in
{
  settings = {
    excludes = [
      "*.lock"
      "package-lock.json"
      ".gitignore"
      "LICENSE"
    ];

    on-unmatched = "debug";

    formatter = {
      # keep-sorted start block=yes newline_separated=yes
      actionlint = skipExample // {
        command = lib.getExe pkgs.actionlint;
        includes = [ ".github/workflows/*.yml" ];
      };

      editorconfig-checker = skipExample // {
        command = lib.getExe pkgs.editorconfig-checker;
        options = [ "-disable-indent-size" ];
        includes = [ "*" ];
        priority = 1;
      };

      keep-sorted = skipExample // {
        command = lib.getExe pkgs.keep-sorted;
        includes = [ "*" ];
      };

      markdown-code-runner = skipExample // {
        command = lib.getExe pkgs.markdown-code-runner;
        options = [
          "--config=${
            pkgs.writers.writeTOML "markdown-code-runner-config" {
              presets.nixfmt = {
                language = "nix";
                command = [ (lib.getExe pkgs.nixfmt) ];
              };
            }
          }"
        ];
        includes = [ "*.md" ];
      };

      nixf-diagnose = skipExample // {
        command = lib.getExe pkgs.nixf-diagnose;
        options = [ "--auto-fix" ];
        includes = [ "*.nix" ];
        priority = -1;
      };

      nixfmt = skipExample // {
        command = lib.getExe pkgs.nixfmt;
        includes = [ "*.nix" ];
      };

      rustfmt = {
        command = lib.getExe pkgs.rustfmt;
        options = [
          "--edition"
          "2024"
          "--config-path"
          "example/rustfmt.toml"
        ];
        includes = [ "example/*.rs" ];
      };

      yamlfmt = skipExample // {
        command = lib.getExe pkgs.yamlfmt;
        options = [
          "-formatter"
          "retain_line_breaks=true"
        ];
        includes = [ "*.yml" ];
      };

      zizmor = skipExample // {
        command = lib.getExe pkgs.zizmor;
        includes = [ ".github/workflows/*.yml" ];
      };
      # keep-sorted end
    };
  };
}
