# Weekly check that recent Tdarr encodes came out right. The old VAAPI setup
# (see tdarr-node.nix) wrote two kinds of broken HEVC; both are fixed, and
# this is the alarm in case either comes back:
#  - SPS mismatch (header 1080, keyframes 1088): repaired losslessly in place
#    by hevc-guard/hevc-fix.sh, the script the 897-file batch used.
#  - Corrupt chroma (pink in the picture itself): can't be repaired, so it
#    only notifies; the file needs redownloading.
# Looks at hevc_vaapi-encoded MKVs under /mnt/data/{movies,shows} changed in
# the last 8 days, each file once (state in ~/.local/state/hevc-guard).
# Run now: `systemctl --user start hevc-guard`, or `hevc-guard 30` for a
# longer look back.
{ ... }:
{
  flake.nixosModules.hevcGuard =
    { pkgs, lib, ... }:
    let
      hevcFix = pkgs.writeShellApplication {
        name = "hevc-fix";
        runtimeInputs = with pkgs; [
          coreutils
          ffmpeg
          gawk
          gnugrep
          jq
          mkvtoolnix-cli
        ];
        text = builtins.readFile ./hevc-guard/hevc-fix.sh;
        # Written as a standalone script; its word splitting is deliberate.
        checkPhase = "";
      };

      guard = pkgs.writeShellApplication {
        name = "hevc-guard";
        runtimeInputs = with pkgs; [
          coreutils
          findutils
          ffmpeg
          gawk
          gnugrep
          gnused
          libnotify
          hevcFix
        ];
        text = ''
          days=''${1:-8}
          lib=/mnt/data
          state=''${XDG_STATE_HOME:-$HOME/.local/state}/hevc-guard
          staged=$lib/transcode_cache/hevc-repair/current.mkv
          mkdir -p "$state" "$(dirname "$staged")"
          touch "$state/checked"
          fixed=() failed=() pink=()

          # Share of strongly magenta pixels (U and V both > 175) in 6
          # frames; clean footage is ~0, the broken encodes were far above 1.
          pinkest() {
            local dur t i
            dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$1")
            for i in 1 2 3 4 5 6; do
              t=$(awk -v d="$dur" -v i="$i" 'BEGIN{print int(d * i / 7)}')
              ffmpeg -hide_banner -nostats -loglevel info -ss "$t" -i "$1" -frames:v 1 -an -sn \
                -filter_complex "[0:v]format=yuv444p,extractplanes=u+v[u][v];[u]lut=c0='if(gt(val,175),255,0)'[ut];[v]lut=c0='if(gt(val,175),255,0)'[vt];[ut][vt]blend=all_mode=multiply,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-" \
                -f null - 2>/dev/null | sed -n 's/.*YAVG=//p'
            done | awk 'BEGIN{m=0} {v=$1/2.55; if (v>m) m=v} END{printf "%.2f", m}'
          }

          while IFS= read -r -d "" f; do
            stamp="$(stat -c %Y "$f")	$f"
            grep -qxF "$stamp" "$state/checked" && continue
            enc=$(ffprobe -v error -select_streams v:0 -show_entries stream_tags=ENCODER,encoder -of csv=p=0 "$f" 2>/dev/null || true)
            case $enc in *vaapi*) ;; *) echo "$stamp" >>"$state/checked"; continue ;; esac

            before=$(stat -c '%s %Y' "$f")
            rm -rf "$state/work"
            mkdir -p "$state/work"
            rc=0
            out=$(hevc-fix "$f" "$state/work/out.mkv" "$state/work/x" 2>&1) || rc=$?
            if [ "$rc" = 0 ] && [ "$(stat -c '%s %Y' "$f")" = "$before" ] &&
              cp "$state/work/out.mkv" "$staged" && mv -f "$staged" "$f"; then
              echo "fixed: $f"
              fixed+=("$(basename "$f")")
            elif [ "$rc" != 3 ]; then
              echo "FAILED: $f"
              printf '%s\n' "$out" >"$state/fail-$(basename "$f").txt"
              failed+=("$(basename "$f")")
            fi
            rm -rf "$state/work" "$staged"

            p=$(pinkest "$f")
            if awk -v p="$p" 'BEGIN{exit !(p > 1)}'; then
              echo "PINK ($p%): $f"
              pink+=("$(basename "$f") ($p%)")
            fi
            echo "$(stat -c %Y "$f")	$f" >>"$state/checked"
          done < <(find "$lib/movies" "$lib/shows" -type f -iname '*.mkv' -mtime "-$days" -print0)

          list() { printf '%s\n' "$@"; }
          [ ''${#fixed[@]} -eq 0 ] ||
            notify-send -a "HEVC guard" "Repaired ''${#fixed[@]} broken HEVC header(s)" "$(list "''${fixed[@]}")" || true
          [ ''${#failed[@]} -eq 0 ] ||
            notify-send -u critical -a "HEVC guard" "Couldn't repair ''${#failed[@]} file(s)" \
              "$(list "''${failed[@]}")
          Details: ~/.local/state/hevc-guard/fail-*.txt" || true
          [ ''${#pink[@]} -eq 0 ] ||
            notify-send -u critical -a "HEVC guard" "Pink video: redownload" "$(list "''${pink[@]}")" || true
          echo "checked; fixed ''${#fixed[@]}, failed ''${#failed[@]}, pink ''${#pink[@]}"
        '';
      };
    in
    {
      environment.systemPackages = [
        guard
        hevcFix
      ];

      systemd.user.services.hevc-guard = {
        description = "Check recent Tdarr HEVC encodes for the old VAAPI bugs";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe guard;
          Nice = 10;
        };
      };
      systemd.user.timers.hevc-guard = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "Sun 03:00";
          Persistent = true;
        };
      };
    };
}
