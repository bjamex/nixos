# Desktop notification when a local disk passes 90%, so a filling disk gets
# noticed before something fails to write. Hourly user timer; each disk alerts
# at most once a day while it stays over (state in ~/.local/state/disk-alert).
# Network shares are skipped (-l): the NAS reports nonsense sizes over CIFS.
{ ... }:
{
  flake.nixosModules.diskAlert =
    { pkgs, lib, ... }:
    let
      threshold = 90;
      check = pkgs.writeShellApplication {
        name = "disk-alert";
        runtimeInputs = with pkgs; [
          coreutils
          libnotify
        ];
        text = ''
          state="''${XDG_STATE_HOME:-$HOME/.local/state}/disk-alert"
          mkdir -p "$state"
          today=$(date +%F)
          df -l -x tmpfs -x devtmpfs -x efivarfs -x overlay -x squashfs \
            --output=pcent,avail,target -B G | tail -n +2 |
            while read -r pct avail mnt; do
              p=''${pct%\%}
              key=$(printf %s "$mnt" | tr / _)
              if [ "$p" -lt ${toString threshold} ]; then
                rm -f "$state/$key"
                continue
              fi
              [ "$(cat "$state/$key" 2>/dev/null)" = "$today" ] && continue
              echo "$mnt at $pct ($avail free)"
              notify-send -a "Disk space" "$mnt is $pct full" \
                "$avail left. See what's using it: ncdu -x $mnt" || true
              echo "$today" >"$state/$key"
            done
        '';
      };
    in
    {
      environment.systemPackages = [ check ];

      systemd.user.services.disk-alert = {
        description = "Notify when a local disk is over ${toString threshold}% full";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe check;
        };
      };
      systemd.user.timers.disk-alert = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnStartupSec = "5min";
          OnUnitActiveSec = "1h";
        };
      };
    };
}
