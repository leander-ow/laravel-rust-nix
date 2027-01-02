# Laravel Rust app with Nix

Next steps:

1. Laravel Rust skeletons ship no `Cargo.lock`. Create one with
   `cargo generate-lockfile`.
2. Add the new files to git: `git add flake.nix Cargo.lock`. Flakes only see
   tracked files.
3. Run `nix build`. It fails once with the hash of the npm dependencies. Put
   that hash in `npmDepsHash` in `flake.nix` and build again.
4. Import `nixosModules.default` on your server and set the app's URL and
   secrets. The README of laravel-rust-nix shows a complete example.
5. Behind nginx (`nginx.enable`), let the app trust the proxy in `src/app.rs`.
   Otherwise every visitor seems to come from 127.0.0.1, which rate limits
   share, and generated URLs start with `http://` even with HTTPS:

   ```rust
   .with_middleware(|middleware, _| {
       middleware.trust_proxies(["127.0.0.1"]);
   })
   ```
