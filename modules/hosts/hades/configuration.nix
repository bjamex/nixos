# hades — headless homelab server (OptiPlex 7080). Tailnet-only services behind
# Caddy on *.swinlab.net; see docs/hades-roadmap.md. Does NOT import common.nix.
{ self, ... }:
{
  flake.nixosModules.hadesConfiguration =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.hadesHardware
        self.nixosModules.hadesDisk
        self.nixosModules.nixCore # nix daemon policy (shared with the desktops)
        self.nixosModules.caDistrust # leaked-CA root blocklist (shared with the desktops)
        self.nixosModules.healthReport # daily status/hades.md in the handoff repo
        self.nixosModules.tailscale
        self.nixosModules.secretspec # secrets wiring for migrated services
        self.nixosModules.caddy # reverse proxy for *.swinlab.net (tailnet-only)
        self.nixosModules.uptimeKuma # pilot service behind Caddy
      ];

      # --- Boot ---
      boot.loader = {
        systemd-boot.enable = true;
        efi.canTouchEfiVariables = true;
      };

      # --- Networking ---
      networking.hostName = "hades";
      networking.firewall.enable = true;

      # Headless server — no local console once deployed, so SSH is open on
      # every interface (styx/void open it on tailscale0 alone, see
      # desktop-ssh.nix). Port 22 is opened by the openFirewall default.
      services.openssh = {
        enable = true;
        settings = {
          PasswordAuthentication = false;
          PermitRootLogin = "no";
        };
      };

      # --- Locale & Time ---
      time.timeZone = "Australia/Brisbane";
      i18n.defaultLocale = "en_AU.UTF-8";

      # --- Memory ---
      # Only 16GB RAM (vs. Proxmox's 128GB), so lean on zram to stretch it
      # before revisiting a hardware upgrade — see docs/hades-roadmap.md.
      zramSwap.enable = true;

      # --- Secrets ---
      # `pass` (GPG-encrypted Unix password-store) on the box — no cloud, no
      # account, no boot-time external dependency. The encrypted store and the
      # GPG key live under /var/lib/secretspec (root-only, never committed); see
      # the pass setup steps in docs/hades-roadmap.md.
      services.secretspec = {
        provider = "pass";
        providerEnvironment = {
          PASSWORD_STORE_DIR = "/var/lib/secretspec/password-store";
          GNUPGHOME = "/var/lib/secretspec/gnupg";
        };
        providerPackages = [
          pkgs.pass
          pkgs.gnupg
        ];
      };

      # No ts-toggle here: see tailscale.nix.
      myTailscale.toggle = false;

      # --- Virtualisation ---
      # podman backend for oci-containers, used to migrate services off the
      # Proxmox Docker host (see docs/hades-roadmap.md).
      virtualisation.oci-containers.backend = "podman";

      # --- Users ---
      # wheel needs a password for sudo and root can't SSH in, so swin must have
      # one or every nixos-rebuild means the console. The hash stays on the box:
      # before the first boot, as root on the installer,
      #   mkdir -p /mnt/var/lib/secrets && mkpasswd -m yescrypt > /mnt/var/lib/secrets/swin.hash
      #   chmod 600 /mnt/var/lib/secrets/swin.hash
      users.users.swin = {
        isNormalUser = true;
        description = "Brett James";
        extraGroups = [ "wheel" ];
        hashedPasswordFile = "/var/lib/secrets/swin.hash";
        # SSH key is injected at deploy time, not committed here — see
        # docs/hades-roadmap.md (Phase 1).
        openssh.authorizedKeys.keys = [ ];
      };

      # --- Packages ---
      environment.systemPackages = with pkgs; [
        git
        vim
      ];

      system.stateVersion = "25.11";
    };
}
