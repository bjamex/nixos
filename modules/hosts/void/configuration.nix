# void — laptop. Everything shared with styx comes from common.nix; this file
# holds only what is void-specific.
{ self, ... }:
{
  flake.nixosModules.voidConfiguration =
    { pkgs, lib, ... }:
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

      # --- SSH ---
      # From styx over Tailscale: `ssh void` (Tailscale name void-1). common.nix
      # turns sshd off on desktops; void runs it, but port 22 opens on
      # tailscale0 alone, never on whatever Wi-Fi the laptop joins. Key-only,
      # styx's key.
      services.openssh = {
        enable = lib.mkForce true;
        openFirewall = false;
        settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
          PermitRootLogin = "no";
          AllowUsers = [ "swin" ];
        };
      };
      networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22 ];
      users.users.swin.openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFCBT9pNsK0DAVEl6tmTDQiPEwLzIJHhhB763Os+R9Vs swin@styx"
      ];

      # --- Locale & Time ---
      i18n.extraLocaleSettings = {
        LC_ADDRESS = "en_AU.UTF-8";
        LC_IDENTIFICATION = "en_AU.UTF-8";
        LC_MEASUREMENT = "en_AU.UTF-8";
        LC_MONETARY = "en_AU.UTF-8";
        LC_NAME = "en_AU.UTF-8";
        LC_NUMERIC = "en_AU.UTF-8";
        LC_PAPER = "en_AU.UTF-8";
        LC_TELEPHONE = "en_AU.UTF-8";
        LC_TIME = "en_AU.UTF-8";
      };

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
      # No Pause/Break on the laptop keyboard; small.en suits the Intel iGPU.
      myVoxtype = {
        key = "RIGHTALT";
        model = "small";
      };

      # --- Packages (void-only; shared set lives in common.nix) ---
      environment.systemPackages = with pkgs; [
      ];

      system.stateVersion = "25.11";
    };
}
