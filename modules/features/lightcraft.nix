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
# Upstream's package.nix wraps dbus into LD_LIBRARY_PATH for rfd's portal file
# dialogs, so the dbus re-wrap this module used to carry (≤ v0.7) is gone.
#
# cargoDeps override (since v0.23.0): Cargo.lock pulls storytold/craft-libs at
# several git revs, so the same crate name+version appears more than once
# (craft-cms 0.1.0 ×2, ...). Upstream's cargoLock/importCargoLock vendors
# every crate into one flat name-version dir and dies on the duplicate
# ("ln: ... craft-cms-0.1.0/...: Permission denied"). fetchCargoVendor puts each
# git source in its own dir, so it copes. The cost is a hash to bump with each
# release: after `tack update lightcraft`, build, and paste the "got:" hash.
# Drop the override once Cargo.lock is back to one craft-libs rev
# (grep -o 'craft-libs?rev=[0-9a-f]*' Cargo.lock | sort -u).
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
        (inputs.lightcraft.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
          doCheck = false;
          cargoDeps = pkgs.rustPlatform.fetchCargoVendor {
            inherit (old) src;
            hash = "sha256-nDKNJpIQdz40G7mQfOI882uRqiIMxG88hhoAhAiZ9Jk=";
          };
          preConfigure = ''
            for crate in $(sed -n '/^\[\[patch.unused\]\]/{n;s/^name = "\(.*\)"/\1/p}' Cargo.lock); do
              sed -i "/^\[patch\./,/^\[/{/^$crate = /d}" Cargo.toml
            done
            sed -i -e '/^\[\[patch.unused\]\]/,$d' Cargo.lock
            sed -i -e '$!b' -e '/^$/d' Cargo.lock
          '';
        }))
      ];
    };
}
