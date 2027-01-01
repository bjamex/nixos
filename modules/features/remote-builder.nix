# Offload Nix builds to the Proxmox builder LXC (modules/hosts/builder,
# 32 cores / 48 GB), and use it as a LAN binary cache. Shared by styx and void.
#
# nix-daemon connects as root with a per-machine key that isn't committed —
# create it once on each machine with
#   sudo ssh-keygen -t ed25519 -N "" -C "$(hostname)-nix-builder" -f /etc/nix/builder_ed25519
# and add the .pub to users.users.root.openssh.authorizedKeys.keys in
# hosts/builder/configuration.nix (and, until that's deployed, to the
# builder's /root/.ssh/authorized_keys). When the
# builder is unreachable (away from home), Nix builds locally instead.
#
# Cache: the builder serves its store with Harmonia on :5000, so a rebuild on
# one desktop substitutes whatever the other (or the builder) already built.
# Builds that ran on the builder are there already; the ones a desktop ran
# itself (spill-over past the builder's maxJobs, preferLocalBuild) are queued
# by a post-build-hook and pushed with `nix copy` shortly after, or by the
# hourly retry when away. Check with `systemctl status push-to-builder` or
# `journalctl -u push-to-builder`.
{ ... }:
{
  flake.nixosModules.remoteBuilder =
    { config, pkgs, ... }:
    let
      builder = "192.168.0.160";
      queueDir = "/var/lib/push-to-builder";

      # Runs inside nix-daemon after every build, so it must be instant and
      # must never fail (a non-zero exit fails the build): append and leave.
      queueHook = pkgs.writeShellScript "queue-for-builder" ''
        ${pkgs.util-linux}/bin/flock ${queueDir}/lock \
          ${pkgs.bash}/bin/bash -c 'printf "%s\n" $OUT_PATHS >>${queueDir}/queue' || true
      '';
    in
    {
      nix = {
        distributedBuilds = true;
        buildMachines = [
          {
            hostName = builder;
            sshUser = "root";
            sshKey = "/etc/nix/builder_ed25519";
            system = "x86_64-linux";
            maxJobs = 4;
            speedFactor = 2; # prefer it over local builds
            supportedFeatures = [ "big-parallel" ]; # no kvm in an LXC
          }
        ];
        settings = {
          # The builder pulls cache.nixos.org paths itself rather than this
          # machine uploading them over the LAN.
          builders-use-substitutes = true;

          # Ahead of cache.nixos.org (priority 40). Away from home the first
          # lookup times out and Nix skips the cache for 60s; fallback builds
          # anything a broken cache can't deliver. Each attempt is capped at 3s
          # and there are 3 of them (default 5 x 5s), so an unreachable builder
          # costs a rebuild ~10s up front rather than ~30s. download-attempts is
          # global, but 3 still rides out a dropped connection to a real cache.
          extra-substituters = [ "http://${builder}:5000?priority=30" ];
          extra-trusted-public-keys = [ "builder-cache-1:Zc5l+TA/fJRMbj/WRuI/ARN7cW6thqJF10l1nlgsUJI=" ];
          connect-timeout = 3;
          download-attempts = 3;
          fallback = true;

          post-build-hook = queueHook;
        };
      };
      programs.ssh.knownHosts.builder = {
        hostNames = [ builder ];
        publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILksde8DJVyvqTTQKeozIW51GzeC+COPIyaHZiQr6IQD";
      };
      # nix-daemon reaches the builder with the system ssh_config. Without a
      # timeout, every remote build off the LAN waits out a TCP connect before
      # falling back to building here.
      programs.ssh.extraConfig = ''
        Host ${builder}
          ConnectTimeout 3
      '';

      # --- Push local builds ---
      systemd.tmpfiles.rules = [ "d ${queueDir} 0700 root root -" ];

      # Fires whenever the hook appends; the sleep lets a rebuild's burst of
      # builds land in one copy. A failed push (builder unreachable) keeps
      # its batch for the next trigger or the hourly retry.
      systemd.paths.push-to-builder = {
        wantedBy = [ "paths.target" ];
        pathConfig.PathModified = "${queueDir}/queue";
      };
      systemd.services.push-to-builder = {
        description = "Push locally built store paths to the builder cache";
        startAt = "hourly";
        path = with pkgs; [
          bash
          coreutils
          util-linux
          config.nix.package
          openssh
        ];
        environment.NIX_SSHOPTS = "-o ConnectTimeout=5";
        serviceConfig.Type = "oneshot";
        script = ''
          cd ${queueDir}
          sleep 30
          # Move the queue onto any batch a failed run left behind.
          exec 9>lock
          flock 9
          cat queue >>sending 2>/dev/null || true
          rm -f queue
          flock -u 9
          [ -s sending ] || exit 0
          # Away from home: keep the batch and stay quiet (not a failed unit).
          if ! timeout 5 bash -c "</dev/tcp/${builder}/22" 2>/dev/null; then
            echo "Builder unreachable, keeping the batch for later"
            exit 0
          fi
          # Paths GC'd since they were queued are skipped.
          mapfile -t paths < <(sort -u sending | while read -r p; do
            [ -e "$p" ] && echo "$p"
          done)
          if [ ''${#paths[@]} -gt 0 ]; then
            # Local builds are unsigned, and nix copy has the builder check
            # signatures unless told not to; root is a trusted user there, so
            # that check only throws the batch away. Without this flag every
            # push failed at the end and the whole batch went again hourly
            # (2026-12-08 to 12-14, ~31 GB a time).
            nix copy --no-check-sigs \
              --to "ssh-ng://root@${builder}?ssh-key=/etc/nix/builder_ed25519" "''${paths[@]}"
          fi
          rm -f sending
          echo "Pushed ''${#paths[@]} paths"
        '';
      };
    };
}
