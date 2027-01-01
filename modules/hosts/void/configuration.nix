# void — laptop. Everything shared with styx comes from common.nix; this file
# holds only what is void-specific.
{ self, ... }:
{
  flake.nixosModules.voidConfiguration =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.voidHardware
        self.nixosModules.common # shared styx/void desktop foundation
        self.nixosModules.noctalia
        self.nixosModules.budsBattery # earbud battery % in the bar, via BlueZ
        self.nixosModules.voxtype # hold Right Alt to dictate into any window (local Whisper)
        self.nixosModules.remoteBuilder # offload builds to the Proxmox builder LXC

        # Games
        self.nixosModules.wowAddons # daily WoW Forever addon updates
        self.nixosModules.wowSync # WoW addon settings synced with styx (Syncthing)
      ];

      # --- Networking ---
      networking.hostName = "void";

      # --- Hardware ---
      hardware.bluetooth.settings.Policy.JustWorksRepairing = "always";

      # --- Services ---
      services.upower.enable = true;
      # Balanced / power-saver / performance, switchable from Noctalia.
      services.power-profiles-daemon.enable = true;

      # --- Desktop ---
      myHyprland = {
        idleLock = false;
        autoSuspend = false; # suspend/resume doesn't survive cleanly on this hardware, forces relogin
      };

      # --- Apps ---
      # Stremio's GTK client. The UsenetStreamer addon lives on the tailnet
      # (stremio.swinlab.net), so it only shows results with Tailscale up.
      environment.systemPackages = [ pkgs.stremio-linux-shell ];
      # No Pause/Break on the laptop keyboard; small.en suits the Intel iGPU.
      myVoxtype = {
        key = "RIGHTALT";
        model = "small";
      };

      system.stateVersion = "25.11";
    };
}
