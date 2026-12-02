# Nix daemon policy shared by every host. Split out of common.nix because
# hades needs it too but must NOT pull in the rest of common.nix (that module
# is the styx/void *desktop* foundation).
{ ... }:
{
  flake.nixosModules.nixCore = {
    nix = {
      settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        auto-optimise-store = true;
      };

    };

    # Weekly GC. hades is headless and rarely looked at, the desktops churn
    # generations fast; either way, without GC they accumulate indefinitely.
    # nh rather than nix.gc: besides old generations it drops stale GC roots
    # (leftover `result` links, direnv caches) that otherwise pin store
    # paths forever, and always keeps the newest few generations to roll
    # back to however old they are.
    programs.nh = {
      enable = true;
      clean = {
        enable = true;
        dates = "weekly";
        extraArgs = "--keep-since 14d --keep 5";
      };
    };

    nixpkgs.config.allowUnfree = true;
  };
}
