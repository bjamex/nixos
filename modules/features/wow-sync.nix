# WoW Forever addon settings, keybinds and macros kept in step between styx
# and void with Syncthing, over Tailscale only (no discovery, relays or NAT
# traversal; port 22000 is opened on tailscale0 alone).
#
# What syncs is WTF/Account: SavedVariables (account-wide addon settings) and
# each character's folder (their addon settings, macros, keybinds, layout).
# WTF/Config.wtf, the graphics settings, sits outside it and stays per machine.
# Addons themselves don't sync; wow-addons.nix installs the same set on each.
#
# Syncthing's folder is a fixed path, ~/.local/share/wow-forever/Account, and
# `wow-sync-link` turns the game's WTF/Account into a symlink to it, wherever
# the Proton prefix is. The first machine to link seeds it with its settings;
# a later one (a fresh install) moves its own aside to Account.before-sync-*
# and takes the synced set. It runs at login and hourly, and waits while WoW
# is running.
#
# Don't play on both at once: WoW saves on logout and /reload, so the machine
# that saves last wins (Syncthing keeps the 10 previous copies of each file in
# ~/.local/share/wow-forever/Account/.stversions).
#
# Pairing: each machine's Syncthing makes its own device ID on first start.
# Read it with `syncthing device-id --home ~/.config/syncthing` (or the GUI
# at http://127.0.0.1:8384), put it in `peers` below and rebuild both. A peer
# with no id yet is left out, so the folder just has no one to sync with.
{ ... }:
{
  flake.nixosModules.wowSync =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      home = "/home/swin";
      store = "${home}/.local/share/wow-forever/Account";

      # hostName -> Syncthing device ID and Tailscale address.
      peers = {
        styx = {
          id = "WKITWZB-F5YSYI2-HXU7WEM-PQJIX33-LCR7PZB-LPWXTYW-SMAW5GA-JFMZNQO";
          ip = "100.85.129.64";
        };
        void = {
          id = "BUDSOEU-UMR5EGB-YP2P5O4-R4TKKWD-GXBMHOE-62AW4J4-UNKNJQF-WIXZNAI";
          ip = "100.87.37.122";
        };
      };
      others = lib.filterAttrs (name: p: name != config.networking.hostName && p.id != null) peers;

      link = pkgs.writeShellApplication {
        name = "wow-sync-link";
        runtimeInputs = with pkgs; [
          coreutils
          findutils
          procps
        ];
        text = ''
          store="${store}"
          mkdir -p "$store"

          shopt -s nullglob
          found=("$HOME"/.local/share/Steam/steamapps/compatdata/*/pfx/drive_c/"Program Files (x86)/World of Warcraft/_forever_")
          shopt -u nullglob
          if [ ''${#found[@]} -eq 0 ]; then
            echo "No Forever install in any Steam prefix yet, nothing to link"
            exit 0
          fi
          if [ ''${#found[@]} -gt 1 ]; then
            printf 'More than one Forever install, not guessing:\n'
            printf '  %s\n' "''${found[@]}"
            exit 1
          fi
          wtf="''${found[0]}/WTF"
          account="$wtf/Account"

          if [ -L "$account" ]; then
            if [ "$(readlink "$account")" = "$store" ]; then
              echo "WTF/Account already linked to $store"
              exit 0
            fi
            echo "WTF/Account is a symlink to $(readlink "$account"), leaving it"
            exit 1
          fi
          if pgrep -fi 'Wow\.exe' >/dev/null; then
            echo "WoW is running; linking later"
            exit 75
          fi

          mkdir -p "$wtf"
          if [ -d "$account" ]; then
            # Only Syncthing's own .st* entries in the store: nothing synced
            # yet, so this machine's settings seed it.
            if [ -z "$(find "$store" -mindepth 1 -maxdepth 1 ! -name '.st*' -print -quit)" ]; then
              find "$account" -mindepth 1 -maxdepth 1 -exec mv -t "$store" {} +
              rmdir "$account"
              echo "Seeded $store from this machine's WTF/Account"
            else
              aside="$wtf/Account.before-sync-$(date +%Y%m%d-%H%M%S)"
              mv "$account" "$aside"
              echo "Moved this machine's WTF/Account aside to $aside"
            fi
          fi
          ln -s "$store" "$account"
          echo "Linked WTF/Account -> $store"
        '';
      };
    in
    {
      environment.systemPackages = [ link ];

      services.syncthing = {
        enable = true;
        user = "swin";
        group = "users";
        dataDir = home;
        configDir = "${home}/.config/syncthing";
        guiAddress = "127.0.0.1:8384";
        openDefaultPorts = false;
        overrideDevices = true;
        overrideFolders = true;
        settings = {
          options = {
            globalAnnounceEnabled = false;
            localAnnounceEnabled = false;
            relaysEnabled = false;
            natEnabled = false;
            urAccepted = -1;
          };
          devices = lib.mapAttrs (_: p: {
            inherit (p) id;
            addresses = [
              "tcp://${p.ip}:22000"
              "quic://${p.ip}:22000"
            ];
          }) others;
          folders.wow-forever-account = {
            label = "WoW Forever WTF/Account";
            path = store;
            devices = lib.attrNames others;
            # WoW's own .bak copies of each SavedVariables file, and the
            # client's .old leftovers.
            ignorePatterns = [
              "*.bak"
              "*.old"
            ];
            versioning = {
              type = "simple";
              params.keep = "10";
            };
          };
        };
      };

      networking.firewall.interfaces.tailscale0 = {
        allowedTCPPorts = [ 22000 ];
        allowedUDPPorts = [ 22000 ];
      };

      systemd.user.services.wow-sync-link = {
        description = "Link WoW Forever's WTF/Account to the Syncthing folder";
        wantedBy = [ "default.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe link;
          # 75 = WoW running: try again in 30 min.
          Restart = "on-failure";
          RestartSec = "30min";
        };
      };
      # Hourly too, so a fresh install gets linked without a relogin.
      systemd.user.timers.wow-sync-link = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "hourly";
          Persistent = true;
        };
      };
    };
}
