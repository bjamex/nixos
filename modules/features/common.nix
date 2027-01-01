# Shared desktop foundation for styx and void — every module and setting both
# hosts use lives here, so adding something to "my machines" is a one-place
# edit. Host files keep only genuine differences (monitors, mounts, host-only
# services/packages). hades does NOT import this (headless server).
{ self, inputs, ... }:
{
  flake.nixosModules.common =
    { pkgs, lib, ... }:
    {
      imports = [
        inputs.lix-module.nixosModules.lixFromNixpkgs
        self.nixosModules.nixCore # nix daemon policy (shared with hades)
        self.nixosModules.ncro # races narinfo lookups across all binary caches
        self.nixosModules.caDistrust # leaked-CA root blocklist (shared with hades)
        self.nixosModules.swinHome # hjem dotfiles for swin

        # Desktop session
        self.nixosModules.login
        self.nixosModules.hyprland
        self.nixosModules.webapps # URLs as launcher entries (see myWebApps)
        self.nixosModules.wayscriber # screen annotation overlay (mod+ALT binds)
        self.nixosModules.fonts
        self.nixosModules.pipewire
        self.nixosModules.fileManager
        self.nixosModules.diskAlert # notify when a local disk passes 90%
        self.nixosModules.healthReport # daily status/<host>.md in the handoff repo

        # Terminal & editor
        self.nixosModules.kitty
        self.nixosModules.shell
        self.nixosModules.neovim
        self.nixosModules.herdr
        self.nixosModules.herdrApp

        # Network & sync
        self.nixosModules.tailscale
        self.nixosModules.smb
        self.nixosModules.insync

        # Apps
        self.nixosModules.gaming
        self.nixosModules.thunderbird
        self.nixosModules.bambuStudio
        self.nixosModules.lightcraft
        self.nixosModules.solidcraft
        self.nixosModules.craftApps # the rest of the ArtCraft suite
        self.nixosModules.mailcraft
      ];

      # --- Boot ---
      boot = {
        loader.systemd-boot.enable = true;
        loader.efi.canTouchEfiVariables = true;
        kernelPackages = pkgs.linuxPackages_latest;
      };

      # --- Memory ---
      # Compressed swap in RAM (zstd, up to half of RAM, used only as needed),
      # ahead of the disk swap partition, which stays as the overflow.
      zramSwap.enable = true;

      # --- Networking ---
      networking = {
        networkmanager.enable = true;
        networkmanager.dns = "systemd-resolved";
        firewall.enable = true;
      };
      # Boot otherwise waits ~5.6s for a connection that nothing on a desktop
      # needs at boot (the SMB share is an automount; containers reconnect).
      systemd.services.NetworkManager-wait-online.enable = false;
      services.resolved = {
        enable = true;
        # LLMNR (UDP/TCP 5355) is Windows-style LAN name lookup nothing here
        # uses, and a classic spoofing target on public Wi-Fi (void).
        settings.Resolve.LLMNR = false;
      };
      # Desktops are reachable in person + over Tailscale; no SSH daemon.
      services.openssh.enable = false;

      # --- Locale & Time ---
      time.timeZone = "Australia/Brisbane";
      i18n.defaultLocale = "en_AU.UTF-8";

      # --- Bluetooth ---
      hardware.bluetooth = {
        enable = true;
        powerOnBoot = true;
      };
      services.blueman.enable = true;

      # --- Scanning & Printing ---
      hardware.sane.enable = true;
      services.printing.enable = true;
      services.avahi = {
        enable = true;
        nssmdns4 = true;
        openFirewall = true;
      };

      # --- Shell ---
      # `n` = quick nvim launch (Neovim/LazyVim, see neovim.nix).
      programs.bash.shellAliases.n = "nvim";

      # --- Programs ---
      security.polkit.enable = true;
      programs.appimage = {
        enable = true;
        binfmt = true;
      };

      # --- Virtualisation ---
      virtualisation.docker.enable = true;

      # --- Services ---
      services.flatpak.enable = true;

      # --- Users ---
      users.users.swin = {
        isNormalUser = true;
        description = "Brett James";
        # Hosts append host-specific groups (e.g. styx: input, ratbagd);
        # extraGroups definitions merge across modules.
        extraGroups = [
          "networkmanager"
          "wheel"
          "render"
          "video"
          "docker"
          "scanner"
          "lp"
          "dialout"
        ];
      };

      # --- Packages ---
      environment.systemPackages = with pkgs; [
        # Shell utilities
        (writeShellScriptBin "nwhich" "readlink -f $(which $1)")
        (writeShellScriptBin "cnwhich" "cat $(readlink -f $(which $1))")
        (writeShellScriptBin "md" "mkdir -p \"$1\" && cd \"$1\"")

        # Development
        git
        gh
        claude-code
        bruno
        # Pins this repo's inputs (.tack/pins.toml). From its own pin, built
        # against our nixpkgs: nixpkgs' tack (1.0.1) predates tags and freeze.
        # Wrapped to borrow gh's login when GH_TOKEN isn't set: look and update
        # call GitHub's API, which allows 60 requests an hour without a token
        # (shared by every host behind the home IP) and 5000 with one.
        (symlinkJoin {
          name = "tack";
          paths = [ (callPackage "${inputs.tack}/nix/package.nix" { }) ];
          nativeBuildInputs = [ makeWrapper ];
          postBuild = ''
            wrapProgram $out/bin/tack --run 'if [ -z "''${GH_TOKEN-}" ] && t=$(${lib.getExe gh} auth token 2>/dev/null); then export GH_TOKEN=$t; fi'
          '';
        })

        # Terminal & System
        btop
        ncdu
        baobab
        qdirstat
        fzf
        lazygit

        # Internet & Communication
        inputs.helium.packages.${pkgs.stdenv.hostPlatform.system}.helium
        qbittorrent
        nordpass
        localsend

        # Media & Creative
        ffmpeg # audio/video transcode
        obs-studio
        darktable
        jellyfin-tui
        cliamp
        yt-dlp # cliamp shells out to this for YouTube Music playback
        ani-cli
        loupe
        vlc
        pinta
        krita
        xournalpp

        # Productivity
        impression
        libreoffice
        gnome-calculator
        pdfarranger

        # Networking & Monitoring
        nethogs
        bandwhich
        linssid
        moonlight-qt
        pamixer
        cifs-utils
      ];

      # --- Default apps ---
      # Helium for web links. For media: with no default set, whichever
      # installed app claims a type wins — so adding kdenlive silently made it
      # the opener for mp4/mkv/webm/mp3. Pin VLC for every video/audio type
      # kdenlive claims, plus the other common ones (all checked against
      # vlc.desktop's MimeType list).
      environment.sessionVariables.BROWSER = "helium";
      xdg.mime.defaultApplications =
        lib.genAttrs [
          "text/html"
          "x-scheme-handler/http"
          "x-scheme-handler/https"
          "x-scheme-handler/about"
          "x-scheme-handler/unknown"
        ] (_: "helium.desktop")
        // lib.genAttrs [
          # the 14 kdenlive claims
          "video/mp4"
          "video/x-matroska"
          "video/webm"
          "video/quicktime"
          "video/x-msvideo"
          "video/mpeg"
          "video/3gpp"
          "video/3gpp2"
          "audio/mpeg"
          "audio/mp4"
          "audio/flac"
          "audio/ogg"
          "audio/wav"
          "audio/x-matroska"
          # other common formats
          "video/x-m4v"
          "video/x-flv"
          "video/x-ms-wmv"
          "video/ogg"
          "video/mp2t"
          "video/x-ogm+ogg"
          "video/avi"
          "audio/aac"
          "audio/x-aac"
          "audio/opus"
          "audio/x-flac"
          "audio/x-vorbis+ogg"
          "audio/x-wav"
          "audio/x-ms-wma"
          "audio/x-m4a"
          "audio/mp3"
          "audio/x-mp3"
        ] (_: "vlc.desktop")
        # Same story for images: krita and the craft apps (photocraft,
        # vectorcraft) claim most image types, and photocraft had already
        # taken webp/gif/tiff/bmp/svg. Pin Loupe for every type it claims.
        // lib.genAttrs [
          "image/png"
          "image/jpeg"
          "image/webp"
          "image/gif"
          "image/apng"
          "image/avif"
          "image/heic"
          "image/jxl"
          "image/jp2"
          "image/tiff"
          "image/bmp"
          "image/x-win-bitmap"
          "image/qoi"
          "image/x-qoi"
          "image/vnd.microsoft.icon"
          "image/x-tga"
          "image/x-exr"
          "image/x-dds"
          "image/x-portable-anymap"
          "image/x-portable-bitmap"
          "image/x-portable-graymap"
          "image/x-portable-pixmap"
          "image/x-xbitmap"
          "image/x-xpixmap"
          "image/svg+xml"
          "image/svg+xml-compressed"
        ] (_: "org.gnome.Loupe.desktop")
        # krita also claims PDF and CSV; keep their current openers.
        // {
          "application/pdf" = "com.github.xournalpp.xournalpp.desktop";
          "text/csv" = "calc.desktop";
        }
        # SolidCraft claims STL/3MF; keep sending print files to the slicer.
        // lib.genAttrs [
          "model/stl"
          "model/3mf"
        ] (_: "bambu-studio.desktop");
    };
}
