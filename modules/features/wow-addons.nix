# WoW Forever addon auto-updater: a daily user timer that checks each addon
# suite's GitHub releases (or CurseForge files, for addons only published
# there) and swaps in anything newer. The Battle.net install
# lives in Steam's Proton prefix for the non-Steam "Battle.net" shortcut, whose
# compatdata id differs per machine (and changes if the shortcut is re-added),
# so the updater looks for the one prefix that holds a Forever AddOns folder.
#
# Per suite it remembers the installed release tag and the exact folders that
# release unpacked (~/.local/state/wow-addon-update/<suite>.{tag,folders}).
# An update moves the new folders in, then removes the old ones the release
# dropped, so a release that renames or drops folders (Polestar 0.3.0 did)
# leaves nothing stale and no other addon is touched. Delete a suite's .tag
# file to force a reinstall.
#
# A release that can't be installed as published (no matching asset, a
# checksum mismatch, an odd zip, no Forever TOC left) keeps the installed copy
# and notifies once (<suite>.broken); only network failures retry, every
# 30 min, with a notification once they've failed for about 3 hours.
#
# If WoW is running it waits for the game to close and installs then, so
# files never change under a live client. Logs:
# `journalctl --user -u wow-addon-update`; run now with
# `systemctl --user start wow-addon-update`, or `wow-addon-update --force`
# to install while playing: the notification then says whether /reload is
# enough or, when a release added folders, WoW needs a full restart.
#
# Addons of our own live in ./wow-addons/<Name>/ and are copied in on each run
# whenever the installed copy differs (CarrotClock: carrot on mount, plus a
# tally of the riding time it saved; /carrot).
{ ... }:
{
  flake.nixosModules.wowAddons =
    { pkgs, lib, ... }:
    let
      # A bash glob; `*` is the compatdata id.
      addonsGlob = ''"$HOME"/.local/share/Steam/steamapps/compatdata/*/pfx/drive_c/"Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns"'';

      # suite | GitHub repo | release tag prefix | asset name regex [| pre].
      # spoken-wow publishes several products from one repo, hence the tag
      # prefixes. A trailing "pre" lets that suite take pre-releases, for
      # addons that only ever publish those (WhatsTraining). A repo of
      # `curseforge:<project id>` takes the newest stable file instead (no
      # tag prefix there); with "pre" it takes betas too, never alphas.
      suites = [
        "ellesmereui|EllesmereGaming/EllesmereUI|v|^EllesmereUI-v[0-9.]+\\.zip$"
        # Takes pre-releases: upstream flips fresh builds to pre-release while
        # a hotfix is pending (0.4.2, 2026-11-21). Drop "|pre" for stable-only.
        "polestar|fitzforge/polestar|v|^Polestar-[0-9.]+\\.zip$|pre"
        "spoken|rusty-key/spoken-wow|spoken/v|^Spoken-[0-9.]+\\.zip$"
        "spoken-quests-audio|rusty-key/spoken-wow|quests-audio/v|^SpokenQuestsAudioAll-[0-9.]+\\.zip$"
        # OpenMap tags Forever and retail builds side by side (v0.7.5-beta vs
        # v0.7.1-beta-retail); the asset regex keeps it on the Forever ones.
        "openmap|openmap-world/openmap|v|^OpenMap-v[0-9.]+(-beta)?\\.zip$"
        "foreverlootsparkles|svengabr/ForeverLootSparkles|v|^ForeverLootSparkles-v[0-9.]+-forever\\.zip$"
        "skillup-forever|cjber/skillup-forever|v|^SkillUpForever-v[0-9.]+-forever\\.zip$"
        "handynotes|Nevcairiel/HandyNotes|v|^HandyNotes-v[0-9.]+\\.zip$"
        # Kemayo's Forever treasure/rare pins; needs the HandyNotes core above.
        "handynotes-forever|kemayo/wow-handynotes-forever|v|^HandyNotes_WoWForever-v[0-9]+-forever\\.zip$"
        "whatstraining|fusionpit/WhatsTraining||^WhatsTraining-[0-9.]+(-beta[0-9]+)?\\.zip$|pre"
        # Its Forever support lives in the _Mainline TOCs (Interface 16001).
        "shamanpower|taubut/ShamanPower|v|^ShamanPower-[0-9.]+\\.zip$"
        # DBM rather than BigWigs: BigWigs core loads on Forever but none of
        # its module packs (Classic, LittleWigs) ship Forever encounters yet.
        "dbm-core|DeadlyBossMods/DeadlyBossMods||^DBM-Core-[0-9.]+\\.zip$"
        "dbm-vanilla|DeadlyBossMods/DBM-Vanilla|r|^DBM-Vanilla[A-Za-z_]*-r[0-9]+\\.zip$"
        "dbm-dungeons|DeadlyBossMods/DBM-Dungeons||^DBM-Dungeons-[0-9]+\\.zip$"
        # Herb node memory. Starts empty on Forever: GatherMate2_Data's
        # pre-filled database only ships for retail.
        "gathermate2|Nevcairiel/GatherMate2||^GatherMate2-[0-9.]+\\.zip$"
        # CurseForge/Wago only; one zip for every flavour (its TOC lists 16001).
        "auctionator|curseforge:6124||^Auctionator-[0-9]+\\.zip$"
        # Crafting shopping lists, auction posting and sales history. Its zips
        # are named <commit>-alpha but filed on CurseForge as releases.
        "richsnobsah|curseforge:1809949||^RichSnobsAH-[0-9a-f]+-alpha\\.zip$"
        # AH trading terminal: price charts, deals, crafting profit (/goon).
        # Ships GoonbergTerminal plus GoonbergShare.
        "goonberg-terminal|gusnino123/goonberg|v|^GoonbergTerminal-[0-9.]+\\.zip$"
        # Its daily US/EU price seed, one load-on-demand folder per market
        # (Terminal loads only yours). From CurseForge, not GitHub: GitHub
        # re-uploads it under a fixed "data" tag, so the tag never changes.
        "goonberg-data|curseforge:1844986||^GoonbergData-[0-9.]+\\.zip$"
        # BiS upgrades per slot 1-60 with sources; ships one folder per class.
        # Each class folder is 200-400 MB in memory, so keep only yours enabled.
        "gearquest|curseforge:1698950||^GearQuestForever-v[0-9.]+\\.zip$"
        # Item sources and drop tables; CurseForge/Wago only (its GitHub repo
        # is just the issue tracker). Ships ItemTree, _Data and _Professions.
        "itemtree|curseforge:1711215||^ItemTree-v[0-9.]+-forever\\.zip$"
        # Cheapest-rep planner for Craftsman's Writs, Waylaid Crates and
        # Merchant's Favor (/writ).
        "inriwritmaster|curseforge:1799394||^InriWritMaster-v[0-9.]+-forever\\.zip$"
        # Same job as InriWritMaster plus a guided route (/writs); both
        # auto-accept and hand in writs, so keep only one enabled in game.
        # Routing comes from Shortest Path Forever, a hard dependency.
        "writpath|eekanti/WritPath|v|^WritPath-[0-9.]+\\.zip$"
        "shortestpath-forever|cjber/shortest-path-forever|v|^ShortestPathForever-v[0-9.]+-forever\\.zip$"
        # Profession leveling guide priced from the AH, plus where every
        # recipe drops (Auctionator above is an optional price source).
        "craftersjournal|brunobasas/CraftersJournal|v|^CraftersJournal-v[0-9.]+-forever\\.zip$"
        # RestedXP leveling guides; one zip for every flavour, Forever guides
        # included (its main TOC lists 16001).
        "rxpguides|RestedXP/RXPGuides|v|^RXPGuides-v[0-9.]+\\.zip$"
        # Transmute (plus Mooncloth, Salt Shaker) cooldowns across every alt.
        # Picked over TransmuteTimer, whose TOC only lists Classic Era.
        "pctforever|curseforge:1728486||^ProfessionCooldownTrackerForever-[0-9.]+\\.zip$"
        # Attunement chain tracker (Onyxia, UBRS, MC...); CurseForge-only, and
        # one project ships every flavour, so the regex pins the Forever zips.
        "attune|curseforge:414434||^Attune-Forever-v16001-[0-9]+\\.zip$"
        # Layer swapping (/ls). Since 2026-11-20 Forever hides which layer
        # you're on from addons, so Swap just moves you to another one, with
        # no layer list.
        "layerswap|curseforge:1710286||^LayerSwap-[0-9.]+\\.zip$"
        # Nicknames for players (/cn). EllesmereUI's unit and raid frames show
        # them once its Show Nicknames toggle is on. One zip for every flavour
        # (its TOC lists 16001); the occasional fix-up release adds a letter.
        "customnames|curseforge:867373||^CustomNames-v[0-9.]+[a-z]?\\.zip$"
        # Exports gear and talents for the wowsims.com simulators (/wse). One
        # zip for every flavour (its TOC lists 16001).
        "wowsimsexporter|wowsims/exporter|v|^WowSimsExporter-v[0-9.]+\\.zip$"
        # WeakAuras2 rebuilt for Forever (/fa); takes WeakAuras import strings
        # that work out of combat. Tags carry no prefix (1.4.87). Ships
        # ForeverAuras plus its Options, Templates, Archive and ModelPaths.
        "foreverauras|neroxrw/foreverauras||^ForeverAuras-[0-9.]+\\.zip$"
      ];

      updater = pkgs.writeShellApplication {
        name = "wow-addon-update";
        runtimeInputs = with pkgs; [
          coreutils
          curl
          diffutils
          gnugrep
          jq
          unzip
          procps
          libnotify
        ];
        text = ''
          state="''${XDG_STATE_HOME:-$HOME/.local/state}/wow-addon-update"

          shopt -s nullglob
          found=(${addonsGlob})
          shopt -u nullglob
          if [ ''${#found[@]} -eq 0 ]; then
            echo "No Forever AddOns folder in any Steam prefix, nothing to do"
            exit 0
          fi
          if [ ''${#found[@]} -gt 1 ]; then
            printf 'More than one Forever install, not guessing:\n'
            printf '  %s\n' "''${found[@]}"
            exit 1
          fi
          addons=''${found[0]}
          # --force: install anyway and /reload in game afterwards (WoW only
          # reads addon files at login/reload; brand-new folders still need
          # a full client restart to show up).
          live=false
          if pgrep -fi 'Wow\.exe' >/dev/null; then
            if [ "''${1:-}" = "--force" ]; then
              live=true
            else
              echo "WoW is running; waiting for it to close"
              while pgrep -fi 'Wow\.exe' >/dev/null; do sleep 60; done
              # Let the client finish writing SavedVariables on exit.
              sleep 30
            fi
          fi

          # (No compgen: writeShellApplication's non-interactive bash lacks it.)
          has_toc() {
            local f
            for f in "$1"/*.toc; do
              [ -e "$f" ] && return 0
            done
            return 1
          }

          mkdir -p "$state"
          tmp=$(mktemp -d "$state/tmp.XXXXXX")
          trap 'rm -rf "$tmp"' EXIT
          updated=()
          # Folders a release added: a running client only discovers addon
          # folders at startup, so these need a restart rather than /reload.
          added=()
          # A network failure skips just that suite (its installed folders are
          # only touched after a clean download), and the run then exits
          # non-zero so Restart= tries again in 30 min.
          failed=()
          # A release that can't be installed as published (no matching
          # asset, a bad checksum, an odd zip, no Forever TOC) won't fix
          # itself in 30 min: skip the suite, keep what's installed, and say
          # so once per release instead of retrying.
          broken=()
          broke() {
            echo "$1: $2"
            if [ "$(cat "$state/$1.broken" 2>/dev/null)" != "$tag" ]; then
              echo "$tag" >"$state/$1.broken"
              broken+=("$1 $tag: $2")
            fi
          }

          for entry in ${lib.escapeShellArgs suites}; do
            IFS='|' read -r suite repo prefix assetRe allowPre <<<"$entry"

            fetched=true
            case "$repo" in
              curseforge:*)
                # CurseForge's own site API: keyless, unlike api.curseforge.com.
                # Its newest stable file is reshaped into a GitHub release so
                # everything below serves both sources.
                project=''${repo#curseforge:}
                release=$(curl -fsSL --retry 3 "https://www.curseforge.com/api/v1/mods/$project/files?pageSize=50&sort=dateCreated&sortDescending=true&removeAlphas=true" |
                  jq -c --arg re "$assetRe" --arg project "$project" --arg pre "$allowPre" \
                    '[.data[] | select(.releaseType == 1 or ($pre == "pre" and .releaseType == 2))
                              | select(.fileName | test($re))][0]
                      | if . == null then null else
                          {tag_name: (.fileName | rtrimstr(".zip")),
                           assets: [{name: .fileName,
                                     url: "https://www.curseforge.com/api/v1/mods/\($project)/files/\(.id)/download"}]}
                        end') || fetched=false
                ;;
              *)
                release=$(curl -fsSL --retry 3 "https://api.github.com/repos/$repo/releases?per_page=100" |
                  jq -c --arg p "$prefix" --arg re "$assetRe" --arg pre "$allowPre" \
                    '[.[] | select(.draft | not) | select($pre == "pre" or (.prerelease | not))
                          | select(.tag_name | startswith($p))
                          | select(any(.assets[]; .name | test($re)))][0]') || fetched=false
                ;;
            esac
            if [ "$fetched" = false ]; then
              echo "$suite: couldn't fetch releases, skipping"
              failed+=("$suite")
              continue
            fi
            tag=$(jq -r '.tag_name' <<<"$release")
            if [ "$tag" = "null" ] || [ -z "$tag" ]; then
              echo "$suite: no release found, skipping"
              continue
            fi
            if [ "$(cat "$state/$suite.tag" 2>/dev/null)" = "$tag" ]; then
              echo "$suite: $tag is current"
              continue
            fi

            # Download through the API asset endpoint, not github.com's
            # /releases/download links: those have 504'd while the API kept
            # serving (2026-11-08).
            url=$(jq -r --arg re "$assetRe" \
              '[.assets[] | select(.name | test($re))][0].url' <<<"$release")
            if [ "$url" = "null" ]; then
              broke "$suite" "no asset matching $assetRe"
              continue
            fi
            asset=$(jq -r --arg re "$assetRe" \
              '[.assets[] | select(.name | test($re))][0].name' <<<"$release")
            # GitHub publishes each asset's sha256 as "digest" (CurseForge's
            # site API has nothing equivalent, so those go unchecked).
            digest=$(jq -r --arg re "$assetRe" \
              '[.assets[] | select(.name | test($re))][0].digest // ""' <<<"$release")
            echo "$suite: updating to $tag ($asset)"

            work="$tmp/$suite"
            mkdir -p "$work/x"
            if ! curl -fsSL --retry 3 -H 'Accept: application/octet-stream' -o "$work/$asset" "$url"; then
              echo "$suite: download failed, skipping"
              failed+=("$suite")
              continue
            fi

            case "$digest" in
              sha256:*)
                if [ "$(sha256sum "$work/$asset" | cut -d' ' -f1)" != "''${digest#sha256:}" ]; then
                  broke "$suite" "$asset doesn't match GitHub's sha256, not installing it"
                  continue
                fi
                ;;
            esac
            sums=$(jq -r '[.assets[] | select(.name == "SHA256SUMS")][0].url' <<<"$release")
            if [ "$sums" != "null" ]; then
              if ! curl -fsSL --retry 3 -H 'Accept: application/octet-stream' -o "$work/SHA256SUMS" "$sums"; then
                echo "$suite: couldn't fetch SHA256SUMS, skipping"
                failed+=("$suite")
                continue
              fi
              if ! (cd "$work" && sha256sum -c --ignore-missing SHA256SUMS); then
                broke "$suite" "$asset fails its SHA256SUMS, not installing it"
                continue
              fi
            fi

            # unzip exits 1 on warnings alone, e.g. a Windows-built zip using
            # backslash separators, which it still unpacks into folders.
            rc=0
            unzip -q "$work/$asset" -d "$work/x" || rc=$?
            if [ "$rc" -gt 1 ]; then
              broke "$suite" "couldn't unpack $asset"
              continue
            fi
            # Every top-level entry must be a real addon folder (not a
            # symlink); refuse anything else rather than spraying files into
            # AddOns.
            shopt -s nullglob dotglob
            entries=("$work/x"/*)
            shopt -u nullglob dotglob
            odd=""
            for d in "''${entries[@]}"; do
              if [ -L "$d" ] || [ ! -d "$d" ] || ! has_toc "$d"; then
                odd=$(basename "$d")
                break
              fi
            done
            if [ -n "$odd" ]; then
              broke "$suite" "unexpected '$odd' in $asset, not installing it"
              continue
            fi

            # Multi-flavour zips (DBM ships every expansion's modules) carry
            # folders the Forever client never loads; leave those out. Any
            # 16xxx interface counts, so a Forever patch bumping 16001 to
            # 16002 doesn't make every folder look foreign.
            keep=()
            for d in "''${entries[@]}"; do
              if grep -qsE '^## Interface:.*\b16[0-9]{3}\b' "$d"/*.toc; then
                keep+=("$d")
              else
                echo "$suite: leaving out $(basename "$d") (no Forever TOC)"
              fi
            done
            # Nothing left means the release (or our TOC test) is wrong, not
            # that the suite should be uninstalled: keep what's there.
            if [ ''${#keep[@]} -eq 0 ]; then
              broke "$suite" "no folder in $asset has a Forever TOC, keeping the installed copy"
              continue
            fi

            # Swap: move the new folders in first, then remove old folders
            # the new release dropped, so a failure part-way never leaves
            # the suite missing.
            : >"$work/folders"
            for d in "''${keep[@]}"; do
              name=$(basename "$d")
              grep -qsxF "$name" "$state/$suite.folders" || added+=("$name")
              rm -rf "''${addons:?}/$name"
              mv "$d" "$addons/$name"
              echo "$name" >>"$work/folders"
            done
            if [ -f "$state/$suite.folders" ]; then
              while IFS= read -r old; do
                if [ -n "$old" ] && ! grep -qsxF "$old" "$work/folders"; then
                  rm -rf "''${addons:?}/$old"
                fi
              done <"$state/$suite.folders"
            fi
            mv "$work/folders" "$state/$suite.folders"
            echo "$tag" >"$state/$suite.tag"
            rm -f "$state/$suite.broken"
            rm -rf "$work"
            updated+=("$suite ''${tag##*/}")
          done

          # Our own addons: the repo copy wins whenever it differs. (Their
          # SavedVariables live under WTF/, so nothing of the player's is lost.)
          for src in ${./wow-addons}/*/; do
            name=$(basename "$src")
            if ! diff -rq "$src" "$addons/$name" >/dev/null 2>&1; then
              [ -d "$addons/$name" ] || added+=("$name")
              rm -rf "''${addons:?}/$name"
              cp -r "$src" "$addons/$name"
              chmod -R u+w "$addons/$name"
              updated+=("$name (ours)")
            fi
          done

          if [ ''${#updated[@]} -gt 0 ]; then
            printf -v body '%s\n' "''${updated[@]}"
            if [ "$live" = false ]; then
              notify-send -a "WoW addons" "WoW addons updated" "$body" || true
            elif [ ''${#added[@]} -gt 0 ]; then
              printf -v new '%s\n' "''${added[@]}"
              notify-send -u critical -a "WoW addons" "Restart WoW to load the update" \
                "$body
          New folders (/reload won't find them, quit and relaunch):
          $new" || true
            else
              notify-send -a "WoW addons" "WoW addons updated: /reload to load" "$body" || true
            fi
          fi
          if [ ''${#broken[@]} -gt 0 ]; then
            printf -v body '%s\n' "''${broken[@]}"
            notify-send -a "WoW addons" "WoW addon release skipped" \
              "$body(kept the installed version; it'll be retried when a new release appears)" || true
          fi
          # Network failures retry every 30 min (Restart=); say so once they've
          # kept failing for about 3 hours rather than staying silent.
          if [ ''${#failed[@]} -gt 0 ]; then
            echo "Failed this run: ''${failed[*]}"
            n=$(( $(cat "$state/fail-count" 2>/dev/null || echo 0) + 1 ))
            echo "$n" >"$state/fail-count"
            if [ "$n" -eq 6 ]; then
              notify-send -a "WoW addons" "WoW addon updates keep failing" \
                "''${failed[*]}: journalctl --user -u wow-addon-update" || true
            fi
            exit 1
          fi
          rm -f "$state/fail-count"
        '';
      };
    in
    {
      environment.systemPackages = [ updater ];

      systemd.user.services.wow-addon-update = {
        description = "Update WoW Forever addons from GitHub releases";
        unitConfig = {
          StartLimitIntervalSec = "12h";
          StartLimitBurst = 8;
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe updater;
          # A failed download or API call: try again in 30 min, up to 8
          # times in 12 h, after which the daily timer picks it up again.
          Restart = "on-failure";
          RestartSec = "30min";
          # Waiting for WoW to close can take all evening.
          TimeoutStartSec = "infinity";
        };
      };

      systemd.user.timers.wow-addon-update = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          # Catch up at login if the PC was off at midnight.
          Persistent = true;
          RandomizedDelaySec = "15min";
        };
      };
    };
}
