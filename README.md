# styx

Personal + home server NixOS configuration for `styx` (desktop), `void` (laptop), and `hades` (home server). A flake using `flake-parts`; all `.nix` files under `modules/` are auto-loaded via `import-tree`. Inputs are pinned with [tack](https://docs.manic.systems/tack) rather than flake inputs, so there is no `flake.lock`.

## Structure

```
.tack/
  pins.toml          # Inputs (nixpkgs, lanzaboote, hjem, …), edited by hand or with tack
  pins.lock.json     # Locked revisions, written by `tack update`
  default.nix        # tack's generated resolver, imported by flake.nix
modules/
  hosts/styx/        # Desktop (AMD Ryzen + RX 9070 XT, dual 2560×1440@144)
  hosts/void/        # Laptop (Intel, LUKS encryption)
  hosts/hades/        # Home server (Dell OptiPlex 7080, headless) — see docs/hades-roadmap.md
  features/          # Feature modules imported by each host
  users/swin.nix     # Dotfiles via hjem (kitty, btop, nvim, vscode, GTK)
```

## Deploy

```bash
sudo nixos-rebuild switch --flake .#styx
sudo nixos-rebuild switch --flake .#void

# hades: deployed remotely, see docs/hades-roadmap.md
nixos-anywhere --flake .#hades root@<hades-ip>
```

The `rebuild` shell alias (features/shell.nix) runs the switch for the current host.

## Update

```bash
tack look                                   # what's behind; `tack look -v <pin>` lists commits
tack update                                 # all pins, or name some: `tack update nixpkgs`
nixos-rebuild build --flake .#styx          # build before switching; new nixpkgs can break things
sudo nixos-rebuild switch --flake .#styx
git commit -am "chore: update pins"
```

- `tack undo` backs out the last update (then rebuild).
- lanzaboote, lightcraft, solidcraft, tack and the two PoE trade overlays follow release tags, so `tack update` moves them to the newest release.
- `nixpkgs-pinned` is frozen; only `tack update nixpkgs-pinned` moves it.
- look and update call GitHub's API. On the desktops, the `tack` wrapper (features/common.nix) borrows `gh`'s login for it; elsewhere set `GH_TOKEN` or you get 60 requests an hour.
- `nix flake update` does nothing here.
