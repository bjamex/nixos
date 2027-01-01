# SSH between the two desktops, over Tailscale only: `ssh void` from styx,
# `ssh styx` from void. sshd listens as usual, but port 22 opens on tailscale0
# alone, never on the LAN or whatever Wi-Fi the laptop joins. Key-only, swin
# only, and the only keys trusted are the desktops' own (~/.ssh/id_ed25519 on
# each). A new desktop: add its public key below and its Tailscale name to
# the client aliases.
{ ... }:
{
  flake.nixosModules.desktop-ssh = {
    # --- Server ---
    services.openssh = {
      enable = true;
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
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKylEvWeLlOZK4LKZ2d8hl+8tJLUf/qYNxSf1kaCdVyc swin@void"
    ];

    # --- Client ---
    # Tailscale (MagicDNS) names: void's is void-1, not void.
    programs.ssh.extraConfig = ''
      Host styx
        HostName styx
        User swin
      Host void
        HostName void-1
        User swin
    '';
  };
}
