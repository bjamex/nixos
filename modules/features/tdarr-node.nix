# Tdarr node: styx's RX 9070 XT does the transcoding for the Tdarr server on
# docker-prod-2 (192.168.0.101:8266), which has no GPU. One GPU worker re-encodes
# the library to HEVC via VAAPI (flow "HEVC (styx GPU)" on the server).
#
# Gotchas:
#  - Runs the upstream Docker image, not nixpkgs' services.tdarr: the node must
#    match the server's version (3.x), and nixpkgs is on 2.x. `pull = "always"`
#    keeps it in step with the server, which Dockhand auto-updates weekly.
#  - The image's Mesa (25.2+) is what makes VAAPI work on RDNA4 (gfx1201).
#  - Paths are "mapped": the node sees the same /media and /temp as the server,
#    both bound from the /mnt/data SMB share. /mnt/data is an automount, hence
#    rslave propagation and RequiresMountsFor. transcode_cache must stay
#    writable over SMB (a Windows NTACL on it once blocked that).
#  - The container's use of /mnt/data doesn't count as activity for the
#    automount's 60s idle timeout (smb.nix), and RequiresMountsFor means the
#    idle unmount stops this service first — it killed the first encode after
#    3 minutes. The drop-in below disables the idle unmount on styx only.
#  - Worker limits live on the server, not here: styx = 1 GPU transcode worker,
#    everything else 0. Set them in the web UI (192.168.0.101:8265 → Nodes).
#  - Encodes use the host's ffmpeg and Mesa, not the image's. The image's
#    (Jellyfin ffmpeg 7.1.4, Mesa 25.2.8) had two bugs on RDNA4:
#    - When the height isn't a multiple of 16 it wrote two different HEVC SPSs:
#      the container header says 1080, every keyframe says 1088 with no crop,
#      and hardware decoders (the Shield) show pink/green garbage. 897 files
#      encoded before 2026-11-29 had it; their headers were repaired losslessly
#      (~/hevc-repair on styx).
#    - When the width rounded up to 16 differs from the width rounded up to 64
#      (1440, 1248, 1808, 1816, …) the chroma itself came out corrupt, so the
#      pink is in the picture. Those 23 files were redownloaded.
#    The host ffmpeg runs from the bind-mounted /nix/store; the wrapper drops
#    the image's LD_LIBRARY_PATH and LIBVA_DRIVERS_PATH so it finds its own
#    glibc and /run/opengl-driver's drivers.
{ ... }:
{
  flake.nixosModules.tdarrNode =
    { pkgs, ... }:
    let
      # Runs under the image's /bin/sh: a Nix bash would load the image's glibc.
      # The named device is for hwupload: ffmpeg 9 (unlike the image's 7.1) no
      # longer gives filters the -hwaccel device, so Tdarr's encoder check (a
      # lavfi frame through format=nv12,hwupload) failed and flows fell back to
      # libx265.
      ffmpeg = pkgs.writeScript "tdarr-host-ffmpeg" ''
        #!/bin/sh
        unset LD_LIBRARY_PATH LIBVA_DRIVERS_PATH LIBVA_DRIVER_NAME
        exec ${pkgs.ffmpeg}/bin/ffmpeg \
          -init_hw_device vaapi=va:/dev/dri/renderD128 -filter_hw_device va "$@"
      '';
    in
    {
      virtualisation.oci-containers = {
        backend = "docker"; # docker is already enabled in common.nix
        containers.tdarr-node = {
          image = "ghcr.io/haveagitgat/tdarr_node:latest";
          pull = "always";
          environment = {
            TZ = "Australia/Brisbane";
            PUID = "1000";
            PGID = "1000";
            UMASK_SET = "002";
            nodeName = "styx";
            serverURL = "http://192.168.0.101:8266";
            serverIP = "192.168.0.101";
            serverPort = "8266";
            inContainer = "true";
            ffmpegVersion = "7";
            nodeType = "mapped";
            ffmpegPath = "${ffmpeg}";
          };
          volumes = [
            "/nix/store:/nix/store:ro"
            "/run/opengl-driver:/run/opengl-driver:ro"
            "/var/lib/tdarr-node/configs:/app/configs"
            "/var/lib/tdarr-node/logs:/app/logs"
            "/mnt/data:/media:rslave"
            "/mnt/data/transcode_cache:/temp"
          ];
          extraOptions = [ "--device=/dev/dri:/dev/dri" ];
          # Not journald: Docker logs a container's stderr at error priority,
          # and the node writes its progress bars there (~1000 lines a boot),
          # burying real errors in `journalctl -p err`. `docker logs tdarr-node`
          # still has them.
          log-driver = "local";
        };
      };

      systemd = {
        tmpfiles.rules = [
          "d /var/lib/tdarr-node 0755 swin users - -"
          "d /var/lib/tdarr-node/configs 0755 swin users - -"
          "d /var/lib/tdarr-node/logs 0755 swin users - -"
        ];
        services.docker-tdarr-node.unitConfig.RequiresMountsFor = [ "/mnt/data/transcode_cache" ];

        # Drop-in over the fstab-generated mnt-data.automount (x-systemd.idle-timeout=60
        # in smb.nix) so the share stays mounted under a running node.
        units."mnt-data.automount" = {
          overrideStrategy = "asDropin";
          text = ''
            [Automount]
            TimeoutIdleSec=0
          '';
        };
      };
    };
}
