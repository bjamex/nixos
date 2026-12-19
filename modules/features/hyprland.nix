# Hyprland compositor: the Lua config (binds, window rules, startup), idle and
# lock, plus the helper scripts the binds call. Per-host knobs live under
# `myHyprland.*` (monitor line, mod key, idle lock, auto-suspend).
{ inputs, ... }:
{
  flake.nixosModules.hyprland =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      # Focus an existing Thunderbird window if one is open, else launch it.
      thunderbirdFocusOrOpen = pkgs.writeShellScript "thunderbird-focus-or-open" ''
        addr=$(${config.programs.hyprland.package}/bin/hyprctl -j clients | \
          ${lib.getExe pkgs.jq} -r '[.[] | select(.class == "thunderbird")] | .[0].address // empty')
        if [ -n "$addr" ]; then
          ${config.programs.hyprland.package}/bin/hyprctl dispatch "hl.dsp.focus({ window = \"address:$addr\" })"
        else
          thunderbird
        fi
      '';

      # Toggle mic mute with a sound cue via wpctl's mute-flag path — the same
      # call widget.mic_button uses in noctalia.nix. This flips *only* the mute
      # flag: mic volume stays pinned at 150% and the output sink is never
      # touched. We deliberately avoid `noctalia msg mic-mute`: that internal
      # path copies the live mic volume onto the default speaker sink, so with
      # mic at 150% + overdrive the speakers get slammed to 150% on (un)mute.
      # Trade-off: no dedicated Noctalia mic OSD popup, but the bind is correct.
      micMuteToggle = pkgs.writeShellScript "mic-mute-toggle" ''
        ${pkgs.wireplumber}/bin/wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle
        ${lib.getExe' pkgs.pipewire "pw-play"} ${pkgs.sound-theme-freedesktop}/share/sounds/freedesktop/stereo/audio-volume-change.oga
      '';

      # Toggle global window transparency: flip active/inactive opacity between
      # the themed 0.95 and fully opaque 1.0 (e.g. for accurate photo editing).
      transparencyToggle = pkgs.writeShellScript "transparency-toggle" ''
        hyprctl=${config.programs.hyprland.package}/bin/hyprctl
        cur=$("$hyprctl" getoption decoration:active_opacity -j | ${lib.getExe pkgs.jq} -r '.float')
        # Lua-config Hyprland rejects `keyword`; runtime changes go via `eval`.
        # Opaque when current >= 0.99, so toggle to transparent; else opaque.
        if ${lib.getExe' pkgs.gawk "awk"} "BEGIN { exit !($cur >= 0.99) }"; then
          o=0.95
        else
          o=1.0
        fi
        "$hyprctl" eval "hl.config({ decoration = { active_opacity = $o, inactive_opacity = $o } })"
      '';

      # Toggle a simple screen recording with wf-recorder. First press asks
      # slurp for a region and starts recording to ~/Videos/Recordings; a second
      # press SIGINTs the running wf-recorder, which finalizes the mp4 cleanly.
      screenRecordToggle = pkgs.writeShellScript "screen-record-toggle" ''
        notify=${lib.getExe' pkgs.libnotify "notify-send"}
        # If a recording is already running, stop it (SIGINT flushes the file).
        if ${lib.getExe' pkgs.procps "pkill"} -INT -x wf-recorder; then
          "$notify" "Screen recording" "Stopped — saved to ~/Videos/Recordings"
          exit 0
        fi
        dir="$HOME/Videos/Recordings"
        mkdir -p "$dir"
        file="$dir/$(date +%Y-%m-%d_%H-%M-%S).mp4"
        geom=$(${lib.getExe pkgs.slurp}) || exit 1
        "$notify" "Screen recording" "Recording started"
        ${lib.getExe pkgs.wf-recorder} -g "$geom" -f "$file"
      '';

      # Region OCR — pick a region, pipe the raw PNG straight into tesseract and
      # put the recognised text on the clipboard. Nothing touches disk. Bound to
      # SUPER+CTRL+Print, alongside the plain Print screenshot.
      ocrRegion =
        let
          # eng only: the unqualified package pulls in every language pack.
          tesseractEng = pkgs.tesseract.override { enableLanguages = [ "eng" ]; };
        in
        pkgs.writeShellScript "ocr-region" ''
          notify=${lib.getExe' pkgs.libnotify "notify-send"}
          geom=$(${lib.getExe pkgs.slurp}) || exit 0
          # tesseract takes the PNG on stdin ("-") and writes plain text to stdout.
          text=$(${lib.getExe pkgs.grim} -g "$geom" -t png - | ${tesseractEng}/bin/tesseract - - 2>/dev/null)
          if [ -z "$(printf '%s' "$text" | tr -d '[:space:]')" ]; then
            "$notify" "OCR" "No text found in that selection"
            exit 1
          fi
          printf '%s' "$text" | ${pkgs.wl-clipboard}/bin/wl-copy
          "$notify" "OCR" "Copied $(printf '%s' "$text" | wc -c) characters to the clipboard"
        '';

      # Shadowplay-style rolling replay buffer via gpu-screen-recorder. Started
      # at login (see hyprland.start); it keeps the last 5 min encoded in RAM
      # (VAAPI on this AMD GPU, near-zero cost) and writes nothing until saved.
      # Heads-up: the in-RAM buffer costs a few hundred MB — tune -r/-q if needed.
      gpuReplayDaemon = pkgs.writeShellScript "gpu-replay-daemon" ''
        dir="$HOME/Videos/Replays"
        mkdir -p "$dir"
        exec ${lib.getExe pkgs.gpu-screen-recorder} \
          -w screen \
          -f 60 \
          -a default_output \
          -c mp4 \
          -r 300 \
          -o "$dir"
      '';

      # Quit the session without shredding config files. Some apps only persist
      # state on a clean quit: darktable rewrites ~/.config/darktable/darktablerc
      # from memory in dt_conf_cleanup, and _conf_save() truncates the file
      # (fopen "wb") *before* writing it — so a SIGKILL at session teardown
      # leaves it 0 bytes and every preference is gone. Ask those windows to
      # close (a Wayland close request is a normal quit), wait for them to
      # actually exit, then tear down Hyprland.
      gracefulExit = pkgs.writeShellScript "hypr-graceful-exit" ''
        hyprctl=${config.programs.hyprland.package}/bin/hyprctl
        jq=${lib.getExe pkgs.jq}

        # Window classes to close politely first. Add classes here as needed.
        want='["org.darktable.darktable"]'

        clients=$("$hyprctl" -j clients)
        sel='.[] | select(.class as $c | $want | index($c))'
        addrs=$(printf '%s' "$clients" | "$jq" -r --argjson want "$want" "$sel | .address")
        pids=$(printf '%s' "$clients" | "$jq" -r --argjson want "$want" "$sel | .pid")

        for addr in $addrs; do
          "$hyprctl" dispatch "hl.dsp.window.close({ window = \"address:$addr\" })"
        done

        # Give them up to 15s to write their config, then exit regardless — a
        # stuck app must never leave the session un-exitable.
        for _ in $(seq 1 150); do
          alive=""
          for pid in $pids; do
            kill -0 "$pid" 2>/dev/null && alive=1
          done
          [ -n "$alive" ] || break
          sleep 0.1
        done

        "$hyprctl" dispatch 'hl.dsp.exit()'
      '';

      # Flush the current 5-min buffer to disk. gpu-screen-recorder saves the
      # replay on SIGUSR1. Match with -f: its /proc comm is truncated to 15
      # chars, so -x against the full name would never hit.
      gpuReplaySave = pkgs.writeShellScript "gpu-replay-save" ''
        notify=${lib.getExe' pkgs.libnotify "notify-send"}
        if ${lib.getExe' pkgs.procps "pkill"} -USR1 -f gpu-screen-recorder; then
          "$notify" "Replay saved" "Last 5 min → ~/Videos/Replays"
        else
          "$notify" "Replay buffer not running" "gpu-screen-recorder is not active"
        fi
      '';
    in
    {
      options.myHyprland = {
        monitorLua = lib.mkOption {
          type = lib.types.lines;
          default = ''hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })'';
          description = "Per-host hl.monitor(...) Lua calls. Default auto-detects all outputs.";
        };

        mod = lib.mkOption {
          type = lib.types.str;
          default = "SUPER";
          description = ''
            Modifier chord for the built-in binds below (hyprlua `+`-joined
            string, e.g. "SUPER + ALT"). Give a host its own combo when Moonlight
            in from another Hyprland box, so the mod key doesn't collide with the
            local compositor's binds and get eaten before it reaches the stream.
          '';
        };

        autoSuspend = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether hypridle suspends the machine after the idle timeout. Disable on always-on desktops.";
        };

        idleLock = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether hypridle locks the screen after the idle timeout. Disable on trusted always-on desktops.";
        };

        extraBindsLua = lib.mkOption {
          type = lib.types.lines;
          default = "";
          description = ''
            Extra `hl.bind(...)` Lua appended after the built-in binds, so a
            feature module can own its own keybind instead of this file carrying a
            bind for something it doesn't otherwise know about. `mod` is in scope.
          '';
        };

        extraStartupExec = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            Extra commands (store paths or plain executables) run via `hl.exec_cmd`
            on `hyprland.start`, alongside the built-ins below. Use this instead of
            editing the Lua block directly so other feature modules (e.g. wayscriber,
            insyncNotify) can hook into session startup and inherit Hyprland's
            WAYLAND_DISPLAY / HYPRLAND_INSTANCE_SIGNATURE — a systemd user service
            on default.target does not have these.
          '';
        };
      };

      config = {
        programs.hyprland = {
          enable = true;
          # PR #14897 was carried as a patch when Hyprland was on 0.55.x; it is
          # now merged upstream (0.55.3+), so the override was dropped — applying
          # it again fails with "previously applied".
          #
          # PR #16808 (merged 2026-11-13, after 0.57.2): 0.57.2 holds a drag
          # until the drop's file operation finishes, so a prompt the target
          # shows mid-drop (Luciole's drop menu and "Item Already Exists",
          # luciole#26/#99) gets no pointer input and freezes clicks everywhere
          # until Esc. Drop this override once nixpkgs ships 0.57.3+ — the
          # build then fails with "previously applied".
          package = pkgs.hyprland.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [
              (pkgs.fetchpatch {
                name = "hyprland-pr16808-dnd-action-negotiation.patch";
                url = "https://github.com/hyprwm/Hyprland/commit/0767f6347a69607638a4f93b3cd613af15a121e0.patch";
                hash = "sha256-SIjrHuZJ2XM1EdnILW0icu/B5Z853Ufcc6zlM2IoscY=";
              })
            ];
          });
        };

        xdg.portal.config.hyprland = {
          default = [
            "hyprland"
            "gtk"
          ];
          "org.freedesktop.impl.portal.FileChooser" = "gtk";
        };

        environment.systemPackages = with pkgs; [
          hyprlock
          hypridle
          grimblast
          wf-recorder # simple Wayland screen recorder (see screenRecordToggle bind)
          gpu-screen-recorder # GPU-encoded capture + replay buffer (see gpuReplay* )
          slurp # region picker for wf-recorder / grimblast
          wl-clipboard # grimblast copy* needs wl-copy
          inputs.noctalia.packages.${pkgs.stdenv.hostPlatform.system}.default
        ];

        hjem.users.swin.files = {
          ".config/hypr/hyprland.lua".text = ''
            -- Monitor (host-specific; see myHyprland.monitorLua)
            ${config.myHyprland.monitorLua}

            -- Startup
            hl.on("hyprland.start", function()
              -- xdg-desktop-portal 1.22 refuses to start unless
              -- graphical-session.target is active, and without it Discord
              -- streaming, OBS and screenshots silently lose their portal. Up to
              -- 0.56 the plain start-hyprland session never activated it, so this
              -- started nixos-fake-graphical-session.target to pull it up. 0.57
              -- starts hyprland-session.target itself (hyprwm/Hyprland#15776),
              -- which BindsTo graphical-session.target, so that is gone. If the
              -- portal goes missing again, check `systemctl --user status
              -- hyprland-session.target` first.
              hl.exec_cmd("noctalia")
              hl.exec_cmd("${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1")
              hl.exec_cmd("insync start")
              -- wl-clip-persist removed: it drained every Wayland selection, and
              -- Hyprland leaks a pipe fd per transfer. EE2's price-check hotkey
              -- (synthetic Ctrl+C) fired these rapidly in PoE2, exhausting
              -- Hyprland's RLIMIT_NOFILE (524288) → 40% CPU busy-loop + sluggish
              -- desktop.
              hl.exec_cmd("hypridle")
              hl.exec_cmd("${gpuReplayDaemon}")
              ${lib.concatMapStringsSep "\n              " (
                cmd: ''hl.exec_cmd("${cmd}")''
              ) config.myHyprland.extraStartupExec}
            end)

            -- Animation curves
            hl.curve("snap",   { type = "bezier", points = {{0.25, 1.0}, {0.5, 1.0}} })
            hl.curve("linear", { type = "bezier", points = {{0.0,  0.0}, {1.0, 1.0 }} })

            hl.animation({ leaf = "windows",     enabled = true, speed = 2, bezier = "snap"   })
            hl.animation({ leaf = "windowsIn",   enabled = true, speed = 2, bezier = "snap",   style = "popin 80%" })
            hl.animation({ leaf = "windowsOut",  enabled = true, speed = 2, bezier = "snap",   style = "popin 80%" })
            hl.animation({ leaf = "windowsMove", enabled = true, speed = 2, bezier = "snap"   })
            hl.animation({ leaf = "workspaces",  enabled = true, speed = 2, bezier = "snap"   })
            hl.animation({ leaf = "border",      enabled = true, speed = 2, bezier = "linear" })
            hl.animation({ leaf = "fade",        enabled = true, speed = 2, bezier = "linear" })
            hl.animation({ leaf = "fadeDim",     enabled = true, speed = 2, bezier = "linear" })

            -- Configuration
            hl.config({
              general = {
                -- Gapless: windows sit flush to each other and the screen edge.
                -- Previous values were gaps_in = 3, gaps_out = 7.
                gaps_in     = 0,
                gaps_out    = 0,
                border_size = 2,
                -- Hand-copied from customPalettes.doomed in noctalia.nix (mPrimary /
                -- mOutline): Hyprland has a Noctalia template, but this config is
                -- a Nix-generated read-only hyprland.lua, so the template's hook
                -- could not write to it. Update both together.
                col = {
                  active_border   = "rgba(51afefff)",
                  inactive_border = "rgba(3f444aff)",
                },
                layout = "dwindle",
              },
              decoration = {
                rounding         = 0,
                active_opacity   = 0.95,
                inactive_opacity = 0.95,
                fullscreen_opacity = 1.0,
                -- Dims the workspace under the scratchpad console so it reads
                -- as an overlay, not a replacement. Only applies while a
                -- special workspace is open, so it costs nothing otherwise.
                dim_special      = 0.6,
                blur = {
                  enabled  = true,
                  passes   = 2,
                  noise    = 0.02,
                  vibrancy = 0.1696,
                },
                shadow = {
                  enabled = false,
                },
              },
              animations = {
                enabled = true,
              },
              dwindle = {
                preserve_split = true,
                force_split    = 2,
              },
              misc = {
                force_default_wallpaper  = 0,
                disable_hyprland_logo    = true,
                disable_splash_rendering = true,
                mouse_move_enables_dpms  = true,
                key_press_enables_dpms   = true,
                -- Honor app activation requests (e.g. EE2's price-check overlay grabbing
                -- focus when it pops up) so it doesn't instantly hide-on-blur on a tap.
                focus_on_activate        = true,
                -- Frame rate for windows with the render_unfocused rule (WoW) while
                -- their workspace is hidden; the default 15 still stalls the game.
                render_unfocused_fps     = 60,
              },
              -- Hyprland 0.57 flips the M27Q into HDR whenever Helium fullscreens a
              -- video (Chromium tags its surface wide-gamut), costing a modeset and
              -- a black screen each way — and on the way out it leaves the
              -- connector's Colorspace at BT2020_RGB, so the desktop stays washed
              -- out until the next modeset. SDR panel anyway: never auto-switch.
              render = {
                cm_auto_hdr = 0,
              },
              -- Since 0.57: a layer mapped after a window went fullscreen (a
              -- Noctalia notification or popup) stays under it instead of
              -- drawing over the game. Only real fullscreen counts — WoW and
              -- fullscreen video; PoE's fake fullscreen still gets overlays.
              layers = {
                allow_new_top_layers_over_existing_fullscreen = false,
              },
              input = {
                kb_layout    = "us,ua",
                follow_mouse = 1,
                accel_profile = "flat",
                -- Every keyboard device keeps its own lock state, and the LEDs follow
                -- whichever sent the last key, so a device that starts with Num Lock
                -- off blanks it for all of them.
                numlock_by_default = true,
                touchpad = {
                  natural_scroll = true,
                  tap_to_click   = true,
                },
              },
            })

            -- Scratchpad — a Quake-style herdr console, ported from Omarchy's
            -- default/hypr/qconsole.lua. mod+S (or mod+grave) drops it down over
            -- whatever workspace you're on; the workspace underneath dims rather
            -- than being replaced. The first toggle spawns herdr via the
            -- workspace.created handler; after that the same session is only shown and
            -- hidden, so agents keep running while it's away. Its --class is
            -- distinct from the mod+Return instance so the two are tellable
            -- apart in `hyprctl clients`.
            --
            -- Omarchy pins the workspace in the seed command itself
            -- (`[workspace special:herdr silent] ...`) because their looknfeel
            -- turns misc.initial_workspace_tracking off; ours is left at the
            -- default (on), so the spawn is tagged with the workspace it came
            -- from and the bare command is enough.

            -- How much of the usable screen the console covers, from the top.
            local scratchpadShare = 0.5

            -- Sizing the console with a window rule would freeze it at whatever
            -- the screen measured when the window first mapped — Hyprland
            -- resolves those expressions once. Rescaling or switching monitors
            -- afterwards would leave a console that's no longer half of
            -- anything. Gaps are re-applied by the layout instead, so the
            -- console is sized by the gap left underneath it, recomputed on
            -- every layout change. This is what makes it work on both styx's
            -- 1440p panel and void's laptop screen without hardcoded pixels.
            local scratchpadCovering = nil

            local function scratchpadCover(bottom)
              -- Refitting replaces the rule in place rather than stacking a new
              -- one, but it still schedules a monitor/window state refresh, and
              -- monitor.focused fires on every hop between screens. Most hops
              -- don't change the number, so only write when it actually moves.
              if scratchpadCovering == bottom then
                return
              end
              scratchpadCovering = bottom

              hl.workspace_rule({
                workspace = "special:herdr",
                gaps_in   = 0,
                gaps_out  = { top = 0, right = 0, bottom = bottom, left = 0 },

                -- Nothing to highlight in a console that's only ever focused
                -- while open, and an active border reads as a stray frame
                -- around a panel the dimming already sets apart.
                no_border = true,
              })
            end

            -- Seed the console when its workspace first comes up empty. This was
            -- the rule's on_created_empty, which 0.57 deprecates — and since the
            -- rule is rewritten on every refit, it re-raised the deprecation
            -- notice each time.
            hl.on("workspace.created", function(ws)
              if ws.name == "special:herdr" and ws.is_empty then
                hl.exec_cmd("kitty --class herdr-scratch herdr")
              end
            end)

            local function scratchpadFit()
              local monitor = hl.get_active_monitor()

              -- A monitor handle whose output has gone away answers nil to every
              -- field, and layout changes are exactly when that happens, so this
              -- also covers reading height and reserved below.
              if not monitor or not monitor.scale or monitor.scale <= 0 then
                return
              end

              -- This Hyprland's stubs type monitor.reserved as number|table, so
              -- don't assume the struct: a bare number means nothing reserved
              -- per-edge, and a missing field means that edge is clear.
              local reserved = monitor.reserved
              local reservedTop, reservedBottom = 0, 0
              if type(reserved) == "table" then
                reservedTop    = reserved.top or 0
                reservedBottom = reserved.bottom or 0
              end

              -- Monitor dimensions are physical pixels; gaps are logical, so the
              -- scale has to come out before the reserved area (already logical)
              -- comes off.
              local usable = monitor.height / monitor.scale - reservedTop - reservedBottom

              scratchpadCover(math.max(0, math.floor(usable * (1 - scratchpadShare))))
            end

            -- Until a monitor can be read, cover the whole work area rather than
            -- leaving the console unruled, so it's never seeded without its
            -- placement.
            scratchpadCover(0)
            scratchpadFit()

            hl.on("monitor.layout_changed", scratchpadFit)
            hl.on("monitor.focused", scratchpadFit)

            -- The direction names the edge the offset is measured from, not where
            -- the workspace goes: "slide top" drops it down into view, and
            -- "slide bottom" retracts it back up, the way a Quake console does.
            hl.curve("easeOutQuint",   { type = "bezier", points = {{0.23, 1.0}, {0.32, 1.0}} })
            hl.curve("easeInOutCubic", { type = "bezier", points = {{0.65, 0.0}, {0.35, 1.0}} })
            hl.animation({ leaf = "specialWorkspaceIn",  enabled = true, speed = 3, bezier = "easeOutQuint",   style = "slide top" })
            hl.animation({ leaf = "specialWorkspaceOut", enabled = true, speed = 2, bezier = "easeInOutCubic", style = "slide bottom" })

            -- Window rules

            -- Path of Exile
            hl.window_rule({ match = { title = "Path of Exile( 2)?" },        tag = "+poe" })
            hl.window_rule({ match = { class = "steam_app_(238960|2694490)" }, tag = "+poe" })
            hl.window_rule({ match = { tag = "poe" },
              workspace       = "5",
              fullscreen      = true,
              fullscreen_state = "0 2",
              idle_inhibit    = "always",
              rounding        = 0, -- square corners: game fills to the edge, no bg peeking through
            })

            -- World of Warcraft — real fullscreen at the monitor's size, so it
            -- can't be tiled or drag-resized (resizing a Wine/DXVK game mid-
            -- session glitches its swapchain). Matched on title, not class: it
            -- runs as a non-Steam shortcut whose steam_app_<id> class is shared
            -- with the Battle.net launcher. Own workspace (4), clear of PoE on 5.
            -- suppress_event: Wine answers any resize with its own fullscreen
            -- on/off requests, which ping-pong with Hyprland thousands of times
            -- a second — ignore them so only Hyprland decides. activatefocus:
            -- misc.focus_on_activate (kept for EE2) let WoW yank focus to ws4 on
            -- every queue pop, whisper or ready check; it now only gets marked
            -- urgent instead.
            -- render_unfocused: Hyprland stops sending frame callbacks to a window
            -- on a hidden workspace, and with vsync on the game's present call
            -- blocks waiting for them — loading screens crawl and autorun freezes
            -- whenever you switch away. Keep it rendering (at
            -- misc.render_unfocused_fps) instead.
            hl.window_rule({ match = { title = "World of Warcraft" },
              workspace        = "4",
              fullscreen       = true,
              suppress_event   = "fullscreen maximize activatefocus",
              idle_inhibit     = "always",
              render_unfocused = true,
              rounding         = 0,
            })

            -- RimWorld (native Unity build) — same hidden-workspace stall as WoW:
            -- its in-game "run in background" is on, but with no frame callbacks
            -- the vsync'd present blocks and the colony stops ticking.
            hl.window_rule({ match = { class = "RimWorldLinux" }, render_unfocused = true })

            -- PoE overlay tools
            hl.window_rule({ match = { title = "Exiled Exchange 2" },   tag = "+overlay" })
            hl.window_rule({ match = { class = "awakened-poe-trade" },  tag = "+overlay" })
            -- Scalpel (verify class/title with `hyprctl clients`; adjust if it differs)
            hl.window_rule({ match = { class = "Scalpel" },             tag = "+overlay" })
            hl.window_rule({ match = { title = "Scalpel" },             tag = "+overlay" })
            -- PoE Campaign Copilot (Tauri) — main window's title is always
            -- exactly "PoE Campaign Copilot" (Settings/dialogs retitle, this
            -- one doesn't), so this full-match won't catch a browser tab.
            -- Park it on ws5 over the (fake-)fullscreen game, no focus steal.
            hl.window_rule({ match = { title = "PoE Campaign Copilot" },  tag = "+overlay" })
            hl.window_rule({ match = { title = "PoE Campaign Copilot" },
              workspace = "5",
              float     = true,
              no_focus  = true,
              -- Bottom-centred, just above PoE's skill/XP bar. This Hyprland's
              -- move parser has no window-height token, so we can't bottom-
              -- anchor; instead pin the top-left low (y = monitor_h - 200) and
              -- let content grow downward. 200 clears the bottom UI for typical
              -- area-info; raise it if a tall zone list overflows. x = (2560 -
              -- ~1006 width)/2 centres on DP-3. Applied on window open — relaunch
              -- the overlay after changing.
              move      = "777 monitor_h-200",
            })
            hl.window_rule({ match = { tag = "overlay" },
              float      = true,
              no_blur    = true,
              no_shadow  = true,
              border_size = 0,
            })

            -- Calculator — float at a sane size instead of full monitor height
            hl.window_rule({ match = { class = "org.gnome.Calculator" }, float = true, size = { 360, 540 }, center = true })

            -- Steam notifications — float, no focus steal
            hl.window_rule({ match = { title = "notificationtoasts_.*_desktop" }, float = true, no_focus = true })

            -- Keybinds
            local mod = "${config.myHyprland.mod}"

            -- Apps
            hl.bind(mod .. " + Return",       hl.dsp.exec_cmd("kitty herdr"))
            hl.bind(mod .. " + S",            hl.dsp.workspace.toggle_special("herdr"))
            -- grave mirrors mod+S, the way Omarchy binds its scratchpad both
            -- ways. SHIFT throws the focused window in without following it;
            -- Omarchy's other move bind (mod+ALT+S) is wayscriber's here.
            hl.bind(mod .. " + grave",         hl.dsp.workspace.toggle_special("herdr"))
            hl.bind(mod .. " + SHIFT + grave", hl.dsp.window.move({ workspace = "special:herdr", follow = false }))
            hl.bind(mod .. " + N",            hl.dsp.exec_cmd("kitty nvim"))
            hl.bind(mod .. " + W",            hl.dsp.window.close())
            hl.bind(mod .. " + Space",        hl.dsp.exec_cmd("noctalia msg panel-toggle launcher"))
            hl.bind(mod .. " + SHIFT + F",    hl.dsp.exec_cmd("luciole"))
            hl.bind(mod .. " + B",            hl.dsp.exec_cmd("helium"))
            hl.bind(mod .. " + E",            hl.dsp.exec_cmd("${thunderbirdFocusOrOpen}"))
            hl.bind(mod .. " + D",            hl.dsp.exec_cmd("flatpak run com.discordapp.Discord"))
            hl.bind(mod .. " + SHIFT + V",    hl.dsp.exec_cmd("vpn-toggle"))
            hl.bind(mod .. " + SHIFT + F12",  hl.dsp.exec_cmd("${gracefulExit}"))
            hl.bind("Print",                  hl.dsp.exec_cmd("mkdir -p ~/Pictures/Screenshots && grimblast copysave area ~/Pictures/Screenshots/$(date +%Y-%m-%d_%H-%M-%S).png"))
            hl.bind("SHIFT + Print",          hl.dsp.exec_cmd("mkdir -p ~/Pictures/Screenshots && grimblast copysave output ~/Pictures/Screenshots/$(date +%Y-%m-%d_%H-%M-%S).png"))
            hl.bind(mod .. " + Print",        hl.dsp.exec_cmd("mkdir -p ~/Pictures/Screenshots && grimblast copysave active ~/Pictures/Screenshots/$(date +%Y-%m-%d_%H-%M-%S).png"))
            hl.bind(mod .. " + CTRL + Print", hl.dsp.exec_cmd("${ocrRegion}"))
            hl.bind(mod .. " + SHIFT + P",    hl.dsp.exec_cmd("${lib.getExe pkgs.hyprpicker} -a"))
            -- Via logind rather than hyprlock directly, so hypridle's lock_cmd
            -- runs it and an already-locked screen doesn't get a second hyprlock.
            hl.bind(mod .. " + L",            hl.dsp.exec_cmd("loginctl lock-session"))
            hl.bind(mod .. " + SHIFT + R",    hl.dsp.exec_cmd("${screenRecordToggle}"))
            hl.bind(mod .. " + SHIFT + S",    hl.dsp.exec_cmd("${gpuReplaySave}"))

            -- Window management
            -- The key is `mode`: 0.57 silently ignores `type`, which made both
            -- binds toggle real fullscreen (Super+M knocked WoW out of it).
            hl.bind(mod .. " + SHIFT + M", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
            hl.bind(mod .. " + M",         hl.dsp.window.fullscreen({ mode = "maximized" }))
            hl.bind(mod .. " + V",         hl.dsp.window.float({ action = "toggle" }))
            hl.bind(mod .. " + C",         hl.dsp.exec_cmd("gnome-calculator"))
            hl.bind(mod .. " + O",         hl.dsp.exec_cmd("${transparencyToggle}"))
            hl.bind(mod .. " + H",         hl.dsp.window.resize({ x = -640, y = 0, relative = true }))
            hl.bind(mod .. " + SHIFT + W", hl.dsp.window.kill())
            hl.bind(mod .. " + J",         hl.dsp.layout("togglesplit"))
            hl.bind(mod .. " + P",         hl.dsp.window.pin())
            hl.bind(mod .. " + SHIFT + C", hl.dsp.window.center())
            hl.bind(mod .. " + G",         hl.dsp.group.toggle())
            hl.bind(mod .. " + ALT + Tab", hl.dsp.group.next())

            -- Focus between windows
            hl.bind(mod .. " + CTRL + left",  hl.dsp.focus({ direction = "left" }))
            hl.bind(mod .. " + CTRL + right", hl.dsp.focus({ direction = "right" }))
            hl.bind(mod .. " + CTRL + up",    hl.dsp.focus({ direction = "up" }))
            hl.bind(mod .. " + CTRL + down",  hl.dsp.focus({ direction = "down" }))

            -- Resize (repeating: holding the key keeps resizing)
            hl.bind(mod .. " + ALT + left",  hl.dsp.window.resize({ x = -50, y = 0,   relative = true }), { repeating = true })
            hl.bind(mod .. " + ALT + right", hl.dsp.window.resize({ x = 50,  y = 0,   relative = true }), { repeating = true })
            hl.bind(mod .. " + ALT + up",    hl.dsp.window.resize({ x = 0,   y = -50, relative = true }), { repeating = true })
            hl.bind(mod .. " + ALT + down",  hl.dsp.window.resize({ x = 0,   y = 50,  relative = true }), { repeating = true })

            -- Workspace navigation
            hl.bind(mod .. " + left",  hl.dsp.focus({ workspace = "e-1" }))
            hl.bind(mod .. " + right", hl.dsp.focus({ workspace = "e+1" }))
            hl.bind(mod .. " + up",    hl.dsp.focus({ workspace = "e+1" }))
            hl.bind(mod .. " + down",  hl.dsp.focus({ workspace = "e-1" }))
            hl.bind(mod .. " + Tab",   hl.dsp.focus({ workspace = "previous" }))

            -- Move window
            hl.bind(mod .. " + SHIFT + left",  hl.dsp.window.move({ direction = "l" }))
            hl.bind(mod .. " + SHIFT + right", hl.dsp.window.move({ direction = "r" }))
            hl.bind(mod .. " + SHIFT + up",    hl.dsp.window.move({ direction = "u" }))
            hl.bind(mod .. " + SHIFT + down",  hl.dsp.window.move({ direction = "d" }))

            -- Numbered workspaces
            for i = 1, 9 do
              hl.bind(mod .. " + " .. i,            hl.dsp.focus({ workspace = i }))
              hl.bind(mod .. " + SHIFT + " .. i,    hl.dsp.window.move({ workspace = i }))
            end

            -- Mouse
            -- Drag/resize skip fullscreen windows: Hyprland otherwise pulls the
            -- window out of fullscreen and floats it for the drag, which resizes
            -- a fullscreen game (WoW/PoE) mid-session and glitches it.
            local function unless_fullscreen(dsp)
              return function()
                local w = hl.get_active_window()
                if w and w.fullscreen ~= 0 then return end
                hl.dispatch(dsp)
              end
            end
            hl.bind(mod .. " + mouse:272",  unless_fullscreen(hl.dsp.window.drag()),   { mouse = true })
            hl.bind(mod .. " + mouse:273",  unless_fullscreen(hl.dsp.window.resize()), { mouse = true })
            hl.bind(mod .. " + mouse_down", hl.dsp.focus({ workspace = "e+1" }))
            hl.bind(mod .. " + mouse_up",   hl.dsp.focus({ workspace = "e-1" }))

            -- Media / brightness (locked = works on lock screen)
            hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("pamixer -t"),                    { locked = true })
            hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("pamixer -d 5"),                  { locked = true })
            hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("pamixer -i 5"),                  { locked = true })
            hl.bind("XF86AudioMicMute",      hl.dsp.exec_cmd("${micMuteToggle}"),              { locked = true })
            hl.bind("KP_Subtract",           hl.dsp.exec_cmd("${micMuteToggle}"),              { locked = true })
            hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"),          { locked = true })
            hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl set 5%+"),          { locked = true })

            -- Media controls drive jellyfin-tui and YouTube Music (Helium/chromium) together via MPRIS.
            -- Plain playerctl only hits one player, so send to both explicitly.
            local pctl       = "${lib.getExe pkgs.playerctl}"
            local play_pause = pctl .. " -p jellyfin-tui play-pause; " .. pctl .. " -p chromium play-pause"
            local next_song  = pctl .. " -p jellyfin-tui next; "       .. pctl .. " -p chromium next"
            local prev_song  = pctl .. " -p jellyfin-tui previous; "   .. pctl .. " -p chromium previous"

            hl.bind("XF86AudioPlay",          hl.dsp.exec_cmd(play_pause), { locked = true })
            hl.bind("XF86AudioNext",          hl.dsp.exec_cmd(next_song),  { locked = true })
            hl.bind("XF86AudioPrev",          hl.dsp.exec_cmd(prev_song),  { locked = true })
            -- Chords for keyboards without media keys
            hl.bind(mod .. " + backslash",    hl.dsp.exec_cmd(play_pause))
            hl.bind(mod .. " + bracketright", hl.dsp.exec_cmd(next_song))
            hl.bind(mod .. " + bracketleft",  hl.dsp.exec_cmd(prev_song))

            ${config.myHyprland.extraBindsLua}
          '';

          ".config/hypr/hypridle.conf".text = ''
            general {
              lock_cmd         = hyprlock
              before_sleep_cmd = hyprlock
              after_sleep_cmd  = hyprctl dispatch 'hl.dsp.dpms({ action = "on" })'
            }

            ${lib.optionalString config.myHyprland.idleLock ''
              listener {
                timeout  = 300
                on-timeout = hyprlock
              }''}
            ${lib.optionalString config.myHyprland.autoSuspend ''

              listener {
                timeout  = 1800
                on-timeout = systemctl suspend
              }''}
          '';

          ".config/hypr/hyprlock.conf".text = ''
            background {
              monitor =
              color   = rgba(28, 30, 30, 1.0)
              blur_passes = 2
              blur_size   = 7
            }

            input-field {
              monitor          =
              size             = 300, 50
              outline_thickness = 2
              outer_color      = rgb(51afef)
              inner_color      = rgb(282c34)
              font_color       = rgb(fffcf8)
              fade_on_empty    = true
              placeholder_text =
              hide_input       = false
              position         = 0, -80
              halign           = center
              valign           = center
            }

            label {
              monitor     =
              text        = cmd[update:1000] echo "$(date +"%H:%M")"
              color       = rgba(255, 252, 248, 1.0)
              font_size   = 72
              font_family = JetBrains Mono
              position    = 0, 100
              halign      = center
              valign      = center
            }
          '';
        };
      };
    };
}
