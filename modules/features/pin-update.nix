# Weekly pin update, tried in a worktree so ~/styx is never touched: runs
# `tack update` on a fresh `pin-update` branch off origin/main, builds all
# four hosts (the builder LXC too), and commits there when they build. It never pushes or switches,
# and refuses to start while ~/styx has unpushed commits or uncommitted pins;
# the notification says what changed and how to take it:
#   cd ~/styx && git merge pin-update && rebuild
#
# A fixed-output hash that moved with nixpkgs (Caddy's plugin build has) is
# fixed on the spot: the build error's "specified:" hash is swapped for its
# "got:" hash wherever it appears under modules/, and the build retried. Any
# other failure leaves the worktree as it is for a look, with the log in
# ~/.local/state/pin-update/last.log.
#
# styx only (it has the clone and gh's login, which tack's wrapper borrows).
# Run now: `systemctl --user start pin-update`; follow with
# `journalctl --user -fu pin-update`.
{ ... }:
{
  flake.nixosModules.pinUpdate =
    { pkgs, lib, ... }:
    let
      hosts = [
        "styx"
        "void"
        "hades"
        "builder"
      ];
      update = pkgs.writeShellApplication {
        name = "pin-update";
        runtimeInputs = with pkgs; [
          coreutils
          git
          gnugrep
          gnused
          libnotify
        ];
        text = ''
          # nix (Lix) and the gh-wrapped tack come from the system profile.
          export PATH="$PATH:/run/current-system/sw/bin"
          repo=$HOME/styx
          wt=''${XDG_CACHE_HOME:-$HOME/.cache}/styx-pin-update
          state=''${XDG_STATE_HOME:-$HOME/.local/state}/pin-update
          mkdir -p "$state"
          exec > >(tee "$state/last.log") 2>&1

          notify() { notify-send -a "Pin update" "$@" || true; }
          fail() {
            notify -u critical "Pin update: $1" \
              "$2
          Log: ~/.local/state/pin-update/last.log
          Worktree: $wt"
            exit 1
          }

          git -C "$repo" fetch -q origin
          # The update branches off origin/main: if ~/styx has commits or pin
          # changes GitHub hasn't seen, the merge the notification suggests
          # would fight them over the lockfile. Stop and say so instead.
          ahead=$(git -C "$repo" rev-list --count origin/main..main)
          if [ "$ahead" -gt 0 ]; then
            fail "$repo is $ahead commit(s) ahead of origin" \
              "Push main first (cd ~/styx && git push), then: systemctl --user start pin-update"
          fi
          if [ -n "$(git -C "$repo" status --porcelain -- .tack)" ]; then
            fail "$repo has uncommitted pin changes" \
              "Commit and push .tack/ (or git restore it), then: systemctl --user start pin-update"
          fi
          if [ -e "$wt" ]; then
            git -C "$repo" worktree remove --force "$wt"
          fi
          git -C "$repo" worktree prune
          git -C "$repo" worktree add -q -B pin-update "$wt" origin/main
          cd "$wt"

          behind=$(tack look 2>&1 | grep -- '->' || true)
          tack update || fail "tack update failed" "See the log."
          if git diff --quiet -- .tack; then
            echo "All pins already current"
            git -C "$repo" worktree remove --force "$wt"
            exit 0
          fi
          printf 'Changes:\n%s\n' "$behind"

          hashfixes=()
          for host in ${lib.escapeShellArgs hosts}; do
            for attempt in 1 2 3 4; do
              echo "== building $host (attempt $attempt)"
              if nix build --no-link \
                ".#nixosConfigurations.$host.config.system.build.toplevel" \
                2>"$state/err"; then
                continue 2
              fi
              cat "$state/err"
              spec=$(grep -oP 'specified:\s+\Ksha256-\S+' "$state/err" | head -1 || true)
              got=$(grep -oP 'got:\s+\Ksha256-\S+' "$state/err" | head -1 || true)
              files=()
              if [ -n "$spec" ] && [ -n "$got" ]; then
                mapfile -t files < <(grep -rlF -- "$spec" modules || true)
              fi
              if [ ''${#files[@]} -eq 0 ]; then
                fail "$host doesn't build" "$(grep -m3 'error' "$state/err" || tail -3 "$state/err")"
              fi
              echo "hash moved: $spec -> $got in ''${files[*]}"
              sed -i "s|$spec|$got|g" "''${files[@]}"
              hashfixes+=("''${files[@]}")
            done
            fail "$host doesn't build" "Still failing after 4 attempts."
          done

          msg="chore: update pins"
          if [ ''${#hashfixes[@]} -gt 0 ]; then
            msg="$msg

          Fixed-output hashes updated: $(printf '%s\n' "''${hashfixes[@]}" | sort -u | tr '\n' ' ')"
          fi
          git add -A .tack modules
          git commit -q -m "$msg"
          git -C "$repo" worktree remove --force "$wt"
          notify "Pin update ready: all hosts build" \
            "$behind

          cd ~/styx && git merge pin-update && rebuild"
        '';
      };
    in
    {
      environment.systemPackages = [ update ];

      systemd.user.services.pin-update = {
        description = "Weekly tack update, built for every host on a branch";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe update;
          Nice = 10;
        };
      };
      systemd.user.timers.pin-update = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "Sat 10:00";
          # Catch up at login if styx was off.
          Persistent = true;
        };
      };
    };
}
