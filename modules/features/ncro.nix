# ncro (Nix Cache Route Optimizer): a local HTTP proxy in front of every binary
# cache we use. Nix asks one cache at a time per path, in priority order; ncro
# asks all of them at once, takes the first hit, and remembers in SQLite which
# cache had it. It holds no NARs, it only streams them through. Upstream:
# github:manic-systems/ncro (inputs.ncro, pinned by tack). Shared by styx and
# void via common.nix.
#
# Upstreams aren't listed here: they come from every module's
# nix.settings.extra-substituters (gaming, noctalia, remoteBuilder, …) plus
# cache.nixos.org, so a cache added anywhere is raced too. Keep caches in
# extra-substituters (not substituters, which this module sets) and their
# keys in extra-trusted-public-keys; Nix still checks every signature, since
# ncro hands back the upstream's signed narinfo untouched.
#
# Fail-safe: ncro goes in ahead of the others (priority 10), and the caches
# stay configured directly behind it. A hit comes from ncro; a path no cache
# has, or every path if ncro is down, falls through to the direct caches
# exactly as before ncro.
#
# Check it with `systemctl status ncro`, `journalctl -u ncro`, and
# `curl -s localhost:8080/health`.
{ inputs, ... }:
{
  flake.nixosModules.ncro =
    { config, lib, ... }:
    let
      port = 8080;
      # Store params such as ?priority=30 mean something to Nix only, not to
      # an HTTP cache, so ncro gets the bare URL.
      bareUrl = url: lib.removeSuffix "/" (lib.head (lib.splitString "?" url));
      upstreams = lib.unique (
        map bareUrl ([ "https://cache.nixos.org" ] ++ config.nix.settings.extra-substituters or [ ])
      );
    in
    {
      imports = [ inputs.ncro.nixosModules.ncro ];

      services.ncro = {
        enable = true;
        inherit port;
        settings = {
          # No public_key per upstream: the keys are already trusted through
          # the modules that add each cache, and Nix checks signatures itself.
          upstreams = map (url: { inherit url; }) upstreams;
          # journald already timestamps each line.
          logging = {
            format = "text";
            timestamps = false;
          };
        };
      };

      nix.settings.substituters = [ "http://localhost:${toString port}?priority=10" ];
    };
}
