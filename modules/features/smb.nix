# The NAS data share at /mnt/data, automounted on first access. Credentials
# live in /etc/smb-credentials, outside the repo.
{ ... }:
{
  flake.nixosModules.smb = {
    fileSystems."/mnt/data" = {
      device = "//192.168.0.100/data"; # NAS static IP — update if it changes
      fsType = "cifs";
      options = [
        "credentials=/etc/smb-credentials"
        "uid=1000"
        "gid=1000"
        "file_mode=0644"
        "dir_mode=0755"
        "vers=3.0"
        "nofail"
        "x-systemd.automount"
        "x-systemd.idle-timeout=60"
        "x-systemd.requires=network-online.target"
        # Off the LAN every access is a failed mount, and something always
        # asks: gvfsd-recent re-checks a recently opened NAS file every 10s.
        # Give up after 5s instead of CIFS's own ~10s, so a file dialog or
        # `ls /mnt` that brushes the automount doesn't hang as long.
        "x-systemd.mount-timeout=5s"
      ];
    };
  };
}
