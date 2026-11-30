# Inputs are pinned by tack, not flake inputs: they live in .tack/pins.toml
# (locked in .tack/pins.lock.json), which says how to look at and update them.
# `self` isn't a pin, so it's added back for flake-parts.
{
  outputs =
    { self, ... }:
    let
      inputs = (import ./.tack) { } // {
        inherit self;
      };
    in
    inputs.flake-parts.lib.mkFlake { inherit inputs; } (inputs.import-tree ./modules);
}
