# voxtype — system-wide push-to-talk dictation. Hold the key, talk, let go:
# Whisper transcribes on the GPU (Vulkan, like local-llm.nix) and the text is
# typed into whatever has focus, so it works for every agent in herdr (Claude,
# OpenCode/Bonsai, Codex), over `ssh herdr`, in WoW chat, anywhere. Nothing
# leaves the machine. Claude Code's own /voice is Claude-only and cloud-side.
#
# The hotkey is voxtype's built-in evdev listener rather than a Hyprland bind,
# so it doesn't care which compositor is running; it reads /dev/input, hence
# the `input` group below. `myVoxtype.key` picks it (evdev name): Pause/Break
# by default, but laptop keyboards usually lack one, so void holds Right Alt.
#
# The model is fetched into the store instead of `voxtype setup model` so a
# fresh install works with no manual step. The default, large-v3-turbo q5_0,
# is ~550 MB and stays loaded (~1 GB VRAM) for instant response; `myVoxtype.
# model = "small"` takes small.en q5_1 (~190 MB) for an iGPU like void's. More
# ggml models at huggingface.co/ggerganov/whisper.cpp.
#
# The config is a read-only hjem symlink, so `voxtype configure` can't save:
# edit `settings` here and rebuild. Logs: journalctl --user -u voxtype.
#
# A rebuild doesn't start a newly added user service in the running session;
# it starts at the next login, or now with `systemctl --user start voxtype`.
{ ... }:
{
  flake.nixosModules.voxtype =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      cfg = config.myVoxtype;
      voxtype = pkgs.voxtype-vulkan;

      models = {
        large-turbo = pkgs.fetchurl {
          url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin";
          hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
        };
        small = pkgs.fetchurl {
          url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en-q5_1.bin";
          hash = "sha256-v9/0iU3Ldrv2R9ViY+oqlmRUI/FmkXb0hEob+OR4rTA=";
        };
      };
      model = models.${cfg.model};

      settings = {
        state_file = "auto"; # `voxtype status` / `record toggle` read this
        hotkey = {
          enabled = true;
          inherit (cfg) key;
          modifiers = [ ];
          mode = "push_to_talk";
        };
        audio = {
          device = "default"; # ALSA default = PipeWire (pipewire.nix alsa.enable)
          sample_rate = 16000;
          max_duration_secs = 120;
          feedback.enabled = true; # beep on start/stop, since the key gives no other cue
        };
        whisper = {
          model = "${model}";
          language = "en";
          on_demand_loading = false;
        };
        output = {
          mode = "type";
          # dotool first: it types through a uinput virtual keyboard, i.e. real
          # keycodes, which every app understands. wtype (the default first
          # pick) works by uploading a custom keymap that Xwayland/Wine apps
          # ignore — WoW under Proton read its keycodes raw and got "123456789".
          driver_order = [
            "dotool"
            "wtype"
            "clipboard"
          ];
          fallback_to_clipboard = true;
          notification = {
            on_recording_start = false;
            on_recording_stop = false;
            on_transcription = false; # the text appearing is notification enough
            on_no_speech = true;
          };
        };
        # The nixpkgs build ships only the Quickshell OSD frontend, without
        # its QML files, so the waveform panel crash-loops; the beeps do.
        osd.enabled = false;
      };
    in
    {
      options.myVoxtype = {
        key = lib.mkOption {
          type = lib.types.str;
          default = "PAUSE";
          description = "Push-to-talk key, as an evdev key name (PAUSE, RIGHTALT, F13...).";
        };
        model = lib.mkOption {
          type = lib.types.enum (lib.attrNames models);
          default = "large-turbo";
          description = "Whisper model: large-turbo for a discrete GPU, small for an iGPU.";
        };
      };

      config = {
        environment.systemPackages = [ voxtype ];

        # input: the evdev hotkey reads /dev/input. dotool needs /dev/uinput;
        # swin already gets a seat ACL on it today (via another udev rule), but
        # that's incidental; the group makes it explicit.
        hardware.uinput.enable = true;
        users.users.swin.extraGroups = [
          "input"
          "uinput"
        ];

        hjem.users.swin.files.".config/voxtype/config.toml".source =
          (pkgs.formats.toml { }).generate "voxtype-config.toml"
            settings;

        systemd.user.services.voxtype = {
          description = "voxtype push-to-talk dictation";
          wantedBy = [ "graphical-session.target" ];
          partOf = [ "graphical-session.target" ];
          after = [ "graphical-session.target" ];
          serviceConfig = {
            ExecStart = "${lib.getExe voxtype} daemon";
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      };
    };
}
