# voxtype — system-wide push-to-talk dictation. Hold Pause/Break, talk, let go:
# Whisper transcribes on the GPU (Vulkan, like local-llm.nix) and the text is
# typed into whatever has focus, so it works for every agent in herdr (Claude,
# OpenCode/Bonsai, Codex), over `ssh herdr`, in WoW chat, anywhere. Nothing
# leaves the machine. Claude Code's own /voice is Claude-only and cloud-side.
#
# The hotkey is voxtype's built-in evdev listener rather than a Hyprland bind,
# so it doesn't care which compositor is running; it reads /dev/input, which
# needs the `input` group (styx already has it, see configuration.nix).
#
# The model is fetched into the store instead of `voxtype setup model` so a
# fresh install works with no manual step. large-v3-turbo q5_0 is ~550 MB and
# stays loaded (~1 GB VRAM) for instant response; swap in a smaller ggml from
# huggingface.co/ggerganov/whisper.cpp if VRAM is needed back for the LLM.
#
# The config is a read-only hjem symlink, so `voxtype configure` can't save:
# edit `settings` here and rebuild. Logs: journalctl --user -u voxtype.
#
# A rebuild doesn't start a newly added user service in the running session;
# it starts at the next login, or now with `systemctl --user start voxtype`.
{ ... }:
{
  flake.nixosModules.voxtype =
    { pkgs, lib, ... }:
    let
      voxtype = pkgs.voxtype-vulkan;

      model = pkgs.fetchurl {
        url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin";
        hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
      };

      settings = {
        state_file = "auto"; # `voxtype status` / `record toggle` read this
        hotkey = {
          enabled = true;
          key = "PAUSE";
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
      environment.systemPackages = [ voxtype ];

      # dotool needs /dev/uinput. swin already gets a seat ACL on it today (via
      # another udev rule), but that's incidental; the group makes it explicit.
      hardware.uinput.enable = true;
      users.users.swin.extraGroups = [ "uinput" ];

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
}
