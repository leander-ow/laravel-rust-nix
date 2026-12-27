# Checks which pairs of listen addresses the module rejects. Evaluates the
# assertions of a NixOS system per case; builds nothing.
{
  self,
  nixpkgs,
  pkgs,
}:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  # Whether two apps on these hosts and the same port are rejected.
  rejected =
    hostA: hostB:
    let
      app = host: {
        inherit host;
        package = self.packages.${system}.example;
        url = "https://example.com";
        port = 8000;
      };
      server = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          self.nixosModules.default
          {
            services.laravel-rust.apps = {
              a = app hostA;
              b = app hostB;
            };
            system.stateVersion = "26.11";
          }
        ];
      };
    in
    lib.any (
      a: !a.assertion && lib.hasInfix "overlapping addresses" a.message
    ) server.config.assertions;

  cases = {
    # Rejected: the second bind fails with EADDRINUSE.
    "same address" = rejected "127.0.0.1" "127.0.0.1" == true;
    "0.0.0.0 and 127.0.0.1" = rejected "0.0.0.0" "127.0.0.1" == true;
    ":: and 0.0.0.0" = rejected "::" "0.0.0.0" == true;
    "[::] and ::1" = rejected "[::]" "::1" == true;
    "localhost and 127.0.0.1" = rejected "localhost" "127.0.0.1" == true;
    "localhost and ::1" = rejected "localhost" "[::1]" == true;
    # Allowed: both binds succeed.
    "two loopback addresses" = rejected "127.0.0.1" "127.0.0.2" == false;
    "0.0.0.0 and ::1" = rejected "0.0.0.0" "::1" == false;
    "IPv4 and IPv6 loopback" = rejected "127.0.0.1" "::1" == false;
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
assert lib.assertMsg (
  failed == [ ]
) "port check: wrong result for ${lib.concatStringsSep ", " failed}";
pkgs.runCommand "check-port-check" { } "touch $out"
