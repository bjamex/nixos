# LightCraft — photo library and non-destructive raw developer (a clean-room
# Lightroom reimplementation in pure Rust, wgpu/Vulkan UI). Ships two binaries:
# `lightcraft` (the GUI) and `lightcraft-cli` (headless renderer + MCP server).
#
# Not in nixpkgs — pulled from the upstream flake (inputs.lightcraft), pinned to
# a release tag (tack follows its tags, .tack/pins.toml). It's a Rust source
# build with no binary cache, so the first rebuild compiles it. doCheck is off:
# upstream's package runs the
# whole workspace test suite single-threaded, which only slows the rebuild.
# To update: `tack update lightcraft` moves it to the newest release.
#
# Upstream's package.nix now fetches the craft-libs git dependency itself
# (allowBuiltinFetchGit) and wraps dbus into LD_LIBRARY_PATH for rfd's portal
# file dialogs, so the cargoDeps/outputHash and dbus re-wrap overrides this
# module used to carry (≤ v0.7) are gone.
#
# Gotcha: Cargo.toml [patch]es egui crates nothing depends on (egui_demo_lib
# etc.), which Cargo.lock records as [[patch.unused]]. importCargoLock only
# vendors [[package]] entries, so the offline build dies with "patch location
# ... does not contain packages matching". preConfigure (after the vendored-lock
# consistency check) drops those patches from both files — the resolved graph
# is unchanged, so --locked still passes. Delete once upstream stops shipping
# unused patches (grep Cargo.lock for patch.unused).
{ inputs, ... }:
{
  flake.nixosModules.lightcraft =
    { pkgs, ... }:
    {
      environment.systemPackages = [
        (inputs.lightcraft.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs {
          doCheck = false;
          preConfigure = ''
            for crate in $(sed -n '/^\[\[patch.unused\]\]/{n;s/^name = "\(.*\)"/\1/p}' Cargo.lock); do
              sed -i "/^\[patch\./,/^\[/{/^$crate = /d}" Cargo.toml
            done
            sed -i -e '/^\[\[patch.unused\]\]/,$d' Cargo.lock
            sed -i -e '$!b' -e '/^$/d' Cargo.lock
          '';
        })
      ];
    };
}
