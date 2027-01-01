# Daily machine health snapshot, pushed to the private handoff repo as
# status/<hostname>.md. The cloud "Daily Improvement Report" task (7am
# Brisbane) reads it, because it can't reach these machines itself: failed
# units, disks, the last rebuild, whether a reboot is pending, how each
# timer's job last went, and which units logged errors (counts only, never
# message text, since the snapshot leaves the machine).
#
# Runs at 06:30 as swin, so git pushes with swin's GitHub credentials (the
# gh keyring isn't reachable outside a desktop session; git falls back to
# ~/.git-credentials). Persistent catches up at boot when the machine was
# off. Fails (so the unit shows red) when ~/projects/handoff isn't cloned,
# and retries a failed push every 5 min, 4 times an hour. User units (the
# WoW addon updater, pin update) only show while swin's user manager runs.
#
# Run now: `sudo systemctl start health-report`; preview without touching
# git: `health-report --print`; logs: `journalctl -u health-report`.
{ ... }:
{
  flake.nixosModules.healthReport =
    { pkgs, lib, ... }:
    let
      user = "swin";
      report = pkgs.writeShellApplication {
        name = "health-report";
        runtimeInputs = with pkgs; [
          coreutils
          gawk
          git
          gnugrep
          jq
          procps
          systemd
        ];
        text = ''
          host=$(cat /proc/sys/kernel/hostname)
          repo="$HOME/projects/handoff"
          print_only=false
          [ "''${1:-}" = "--print" ] && print_only=true

          # The user manager (and its units) is only reachable while swin
          # has a session or lingers.
          user_ok=false
          runtime_dir="/run/user/$(id -u)"
          if [ -S "$runtime_dir/bus" ]; then
            export XDG_RUNTIME_DIR=$runtime_dir
            user_ok=true
          fi

          when() { [ "$1" -gt 0 ] 2>/dev/null && date -d "@$(($1 / 1000000))" '+%a %d %b %H:%M' || echo "-"; }

          failed() {
            local out
            out=$(systemctl "$1" --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | paste -sd, - || true)
            echo "''${out:-none}"
          }

          # One tab-separated line per timer: name, scope, last run, how that
          # went, next run.
          timer_rows() {
            local scope=$1
            systemctl "$scope" list-timers --all -o json 2>/dev/null |
              jq -r '.[] | [.unit, .activates, (.last // 0), (.next // 0)] | @tsv' |
              while IFS=$'\t' read -r timer svc last next; do
                result=$(systemctl "$scope" show "$svc" -p Result --value)
                state=$(systemctl "$scope" show "$svc" -p ActiveState --value)
                case "$state" in
                  activating | active) status="running" ;;
                  *) status=$result ;;
                esac
                [ "$last" -gt 0 ] 2>/dev/null || status="never ran"
                printf '%s\t%s\t%s\t%s\t%s\n' "''${timer%.timer}" "''${scope#--}" "$(when "$last")" "$status" "$(when "$next")"
              done
          }

          snapshot() {
            local gen switched reboot
            gen=$(readlink /nix/var/nix/profiles/system)
            switched=$(date -d "@$(stat -c %Y "/nix/var/nix/profiles/$gen")" '+%a %d %b %H:%M')
            reboot=no
            if [ "$(readlink /run/booted-system/kernel)" != "$(readlink /run/current-system/kernel)" ] ||
              [ "$(readlink /run/booted-system/initrd)" != "$(readlink /run/current-system/initrd)" ]; then
              reboot="yes (kernel or initrd changed since boot)"
            fi

            local timers
            timers=$(timer_rows --system)
            $user_ok && timers+=$'\n'$(timer_rows --user)
            local bad_timers
            bad_timers=$(awk -F'\t' '$4 !~ /^(success|running|never ran)$/ {print $1 " (" $4 ")"}' <<<"$timers" | paste -sd, - || true)

            local disks full
            # autofs: an unmounted automount point reads as 16Z / -16E.
            disks=$(df -h -x tmpfs -x devtmpfs -x efivarfs -x overlay -x squashfs -x autofs --output=target,size,used,avail,pcent 2>/dev/null |
              tail -n +2 | grep -v '^/nix/store ' | awk -v OFS='\t' '{print $1, $2, $3, $4, $5}')
            full=$(awk -F'\t' '$5+0 >= 85 {print $1 " " $5}' <<<"$disks" | paste -sd, - || true)

            echo "# $host health: $(date '+%a %d %b %Y %H:%M %Z')"
            echo
            echo "- NixOS $(cat /run/current-system/nixos-version), ''${gen##*/} (switched $switched)"
            echo "- Reboot pending: $reboot"
            echo "- $(awk '{printf "up %dd %dh", $1 / 86400, $1 % 86400 / 3600}' /proc/uptime), load $(cut -d' ' -f1-3 /proc/loadavg), memory $(free -h | awk '/^Mem:/ {print $3 " of " $2}') used"
            echo
            echo "## Problems"
            echo
            echo "- Failed system units: $(failed --system)"
            if $user_ok; then
              echo "- Failed user units: $(failed --user)"
            else
              echo "- Failed user units: not checked (${user} not logged in)"
            fi
            echo "- Timer jobs whose last run didn't succeed: ''${bad_timers:-none}"
            echo "- Disks 85% or fuller: ''${full:-none}"
            # Only where the nixos clone lives (styx): unpushed work is what
            # sends the weekly pin update off the rails.
            if [ -d "$HOME/styx/.git" ]; then
              local ahead dirty
              ahead=$(git -C "$HOME/styx" rev-list --count '@{u}..' 2>/dev/null || echo "?")
              dirty=$(git -C "$HOME/styx" status --porcelain 2>/dev/null | wc -l)
              echo "- ~/styx: $ahead unpushed commit(s), $dirty uncommitted file(s)"
            fi
            echo
            echo "## Disks"
            echo
            echo "| Mount | Size | Used | Free | Use |"
            echo "|---|---|---|---|---|"
            awk -F'\t' '{printf "| %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5}' <<<"$disks"
            echo
            echo "## Timers"
            echo
            echo "| Timer | Scope | Last run | Result | Next |"
            echo "|---|---|---|---|---|"
            awk -F'\t' 'NF {printf "| %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5}' <<<"$timers"
            echo
            echo "## Units logging errors, last 24h (counts only)"
            echo
            # Containers on the journald log driver are left out: Docker logs
            # all of a container's stderr at error priority, so a chatty one
            # (ntfy's minutely "INFO Server stats") drowns the real errors.
            local errs
            errs=$(journalctl -q -p err --since -24h -o json --output-fields=_SYSTEMD_UNIT,_SYSTEMD_USER_UNIT,SYSLOG_IDENTIFIER,CONTAINER_NAME 2>/dev/null |
              jq -r 'select(.CONTAINER_NAME == null) | ._SYSTEMD_USER_UNIT // ._SYSTEMD_UNIT // .SYSLOG_IDENTIFIER // "unknown"' |
              sort | uniq -c | sort -rn | head -10 | awk '{printf "- %s: %s\n", $2, $1}' || true)
            echo "''${errs:-- none}"
          }

          if $print_only; then
            snapshot
            exit 0
          fi

          if [ ! -d "$repo/.git" ]; then
            echo "No handoff clone at $repo: clone bjamex/handoff there so this machine reports"
            exit 1
          fi
          cd "$repo"
          git pull -q --rebase --autostash || echo "pull failed, committing on top of the local copy"
          mkdir -p status
          snapshot >"status/$host.md"
          git add "status/$host.md"
          if git diff --cached --quiet; then
            echo "Snapshot unchanged"
            exit 0
          fi
          git commit -q -m "$host: health snapshot $(date +%F)" -- "status/$host.md"
          # Another machine may have pushed in between: rebase and retry.
          for _ in 1 2 3; do
            if git push -q; then
              echo "Pushed status/$host.md"
              exit 0
            fi
            sleep 5
            git pull -q --rebase --autostash
          done
          echo "Push failed; Restart= tries again in 5 min"
          exit 1
        '';
      };
    in
    {
      environment.systemPackages = [ report ];

      systemd.services.health-report = {
        description = "Push a health snapshot of this machine to the handoff repo";
        startAt = "*-*-* 06:30:00";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment.HOME = "/home/${user}";
        # A failed push (or a network that isn't up yet at boot): retry every
        # 5 min, at most 4 times an hour.
        unitConfig = {
          StartLimitIntervalSec = "1h";
          StartLimitBurst = 4;
        };
        serviceConfig = {
          Type = "oneshot";
          User = user;
          ExecStart = lib.getExe report;
          Restart = "on-failure";
          RestartSec = "5min";
        };
      };
      # Catch up at boot or wake when the machine was off at 06:30.
      systemd.timers.health-report.timerConfig.Persistent = true;
    };
}
