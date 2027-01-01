# KORG nanoKONTROL2 as a desk mixer (styx), written in Blood (blood-lang.org).
# A user service (nkmix, sources in nanokontrol/) reads the controller as its
# raw ALSA device and drives PipeWire with wpctl: each fader sets one
# channel's volume, the M button under it mutes that channel (its LED lit
# while muted), and the transport row runs commands (playerctl, the replay
# buffer). Playback streams are found by polling pw-dump every 1.5 s.
#
# Channels, left to right, are `channels` below: "sink"/"source" is the
# default output/input device, "apps" is every playback stream whose
# application name or binary contains one of `apps`, and `rest = true` takes
# whatever no other channel claims. A channel only takes over a stream's
# volume once its fader has moved; after that new streams (Discord
# rejoining, a game starting) get the fader's level.
#
# Knobs, S and R buttons, cycle, track </> and the marker buttons are free.
# The controller must be on its factory CC scene. Its LEDs are put under host
# control on every connect without writing its memory (unplug = factory).
# Logs: journalctl --user -u nanokontrol-mixer.
#
# Blood is pre-alpha and not in nixpkgs: the compiler is upstream's release
# tarball, autoPatchelf'd, and only builds nkmix (the service runs the
# native binary it makes). Releases break code, so it stays pinned. To
# update: bump `version`, convert the tarball's line from the release's
# SHA256SUMS.txt with `nix hash convert --hash-algo sha256 --to sri <hex>`,
# then rebuild; if nkmix no longer compiles, `blood rewrite --to VERSION`
# in nanokontrol/ (see `blood guide upgrading`).
{ ... }:
{
  flake.nixosModules.nanokontrol =
    { pkgs, lib, ... }:
    let
      settings = {
        channels = [
          {
            name = "Master";
            kind = "sink";
          }
          {
            name = "Mic";
            kind = "source";
          }
          {
            name = "Discord";
            kind = "apps";
            apps = [ "discord" ];
          }
          {
            name = "Game / other";
            kind = "apps";
            apps = [
              "wine"
              "steam_app"
              "proton"
            ];
            rest = true;
          }
          {
            name = "Browser";
            kind = "apps";
            apps = [
              "helium"
              "chromium"
              "firefox"
            ];
          }
          {
            name = "Music";
            kind = "apps";
            apps = [
              "cliamp"
              "mpv"
              "spotify"
            ];
          }
          {
            name = "Mail";
            kind = "apps";
            apps = [ "thunderbird" ];
          }
        ];
        # CC number → command; "@replay-save" flushes gpu-screen-recorder's
        # buffer (the same as the Hyprland replay-save bind).
        buttons = [
          {
            cc = 41; # play
            run = [
              "playerctl"
              "play-pause"
            ];
          }
          {
            cc = 42; # stop
            run = [
              "playerctl"
              "stop"
            ];
          }
          {
            cc = 43; # rewind
            run = [
              "playerctl"
              "previous"
            ];
          }
          {
            cc = 44; # fast-forward
            run = [
              "playerctl"
              "next"
            ];
          }
          {
            cc = 45; # record
            run = [ "@replay-save" ];
          }
        ];
      };
      # nkmix's JSON decoder wants every field, so fill the optional ones
      nkmixConfig = settings // {
        channels = map (
          c:
          {
            apps = [ ];
            rest = false;
          }
          // c
        ) settings.channels;
      };

      blood = pkgs.stdenv.mkDerivation rec {
        pname = "blood";
        version = "0.0.30";
        src = pkgs.fetchurl {
          url = "https://github.com/anomalyco/blood/releases/download/v${version}/blood-${version}-linux-x86_64.tar.gz";
          hash = "sha256-Y0cJpd89zqC2kirW1IxCbP6SmH8UV8ShPmeKtJFc8as=";
        };
        sourceRoot = ".";
        nativeBuildInputs = [ pkgs.autoPatchelfHook ];
        dontStrip = true;
        # blood finds std-store/ and share/ next to itself
        installPhase = ''
          runHook preInstall
          mkdir -p $out/libexec $out/bin
          cp -r . $out/libexec/blood
          ln -s $out/libexec/blood/blood $out/bin/blood
          runHook postInstall
        '';
        meta.mainProgram = "blood";
      };

      nkmix = pkgs.stdenv.mkDerivation {
        pname = "nkmix";
        version = "0.1.0";
        src = ./nanokontrol;
        nativeBuildInputs = [
          blood
          pkgs.clang # Blood compiles through Clang 16+
        ];
        buildPhase = ''
          runHook preBuild
          export HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/cache
          blood build -o nkmix
          runHook postBuild
        '';
        doCheck = true;
        checkPhase = ''
          blood test
        '';
        installPhase = ''
          install -Dm755 nkmix $out/bin/nkmix
        '';
        meta.mainProgram = "nkmix";
      };
    in
    {
      systemd.user.services.nanokontrol-mixer = {
        description = "nanoKONTROL2 desk mixer";
        wantedBy = [ "graphical-session.target" ];
        partOf = [ "graphical-session.target" ];
        after = [
          "graphical-session.target"
          "pipewire.service"
        ];
        path = with pkgs; [
          wireplumber # wpctl
          pipewire # pw-dump
          playerctl
          libnotify
          procps # pkill
        ];
        serviceConfig = {
          ExecStart = "${lib.getExe nkmix} ${pkgs.writeText "nanokontrol.json" (builtins.toJSON nkmixConfig)}";
          Restart = "always";
          RestartSec = 5;
        };
      };
    };
}
