# File management: Luciole (Noctalia's Wayland file manager, the default since
# 2026-12-08) with Nautilus/Nemo kept as fallbacks, gvfs mounts, and the MIME
# plumbing that opens Google Drive stub files (.gdoc/.gdsheet) in the browser.
# Luciole is not in nixpkgs: it is source-built from the upstream flake pinned
# in .tack/pins.toml (inputs.luciole, release tags), so `tack update luciole`
# moves it.
{ inputs, ... }:
{
  flake.nixosModules.fileManager =
    { pkgs, lib, ... }:
    let
      luciole = inputs.luciole.packages.${pkgs.stdenv.hostPlatform.system}.default;

      googleDriveMimeTypes = pkgs.stdenv.mkDerivation {
        name = "google-drive-mime-types";
        dontUnpack = true;
        installPhase = ''
          mkdir -p $out/share/mime/packages
          cp ${pkgs.writeText "google-drive.xml" ''
            <?xml version="1.0" encoding="UTF-8"?>
            <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
              <mime-type type="application/x-google-sheets">
                <comment>Google Sheets</comment>
                <glob pattern="*.gdsheet"/>
              </mime-type>
              <mime-type type="application/x-google-doc">
                <comment>Google Doc</comment>
                <glob pattern="*.gdoc"/>
              </mime-type>
              <mime-type type="application/x-google-slides">
                <comment>Google Slides</comment>
                <glob pattern="*.gslides"/>
              </mime-type>
            </mime-info>
          ''} $out/share/mime/packages/google-drive.xml
        '';
      };

      gdocOpener = pkgs.makeDesktopItem {
        name = "gdoc-opener";
        desktopName = "Google Drive Opener";
        # Also handles application/json, since .gdsheet stubs can be detected as json.
        # Falls back to kitty+nvim for regular JSON files.
        exec = "${pkgs.writeShellScript "gdoc-open" ''
          url=$(${lib.getExe pkgs.jq} -r '.url // empty' "$1" 2>/dev/null)
          if [ -n "$url" ]; then
            helium "$url"
          else
            kitty nvim "$1"
          fi
        ''} %f";
        mimeTypes = [
          "application/x-google-sheets"
          "application/x-google-doc"
          "application/x-google-slides"
          "application/json"
        ];
        noDisplay = true;
      };

      # Open text files from the file manager in kitty rather than xterm. The
      # nvim.desktop nixpkgs ships is `Exec=nvim %F` + `Terminal=true`, which
      # leaves the terminal choice to GLib — and with no gnome-terminal/kgx/foot
      # installed its fallback list bottoms out at xterm. That gives a white
      # background, the bitmap `fixed` font and TERM=xterm (no truecolor), so the
      # colorscheme degrades into the washed-out mess you get on double-click.
      nvimKitty = pkgs.makeDesktopItem {
        name = "nvim-kitty";
        desktopName = "Neovim";
        icon = "nvim";
        exec = "kitty nvim %F";
        terminal = false;
        categories = [
          "Utility"
          "TextEditor"
          "Development"
        ];
        # Mirrors nvim.desktop's list (so it wins the same associations) plus the
        # text/plain subtypes that actually turn up here — .log, .md, .toml, .nix.
        mimeTypes = textMimeTypes;
      };

      # Every type nvimKitty claims; reused verbatim for xdg.mime.defaultApplications
      # so a type can never be claimed but left pointing at nvim.desktop.
      textMimeTypes = [
        "text/plain"
        "text/english"
        "text/markdown"
        "text/x-log"
        "text/x-makefile"
        "text/x-c"
        "text/x-c++"
        "text/x-chdr"
        "text/x-csrc"
        "text/x-c++hdr"
        "text/x-c++src"
        "text/x-java"
        "text/x-moc"
        "text/x-pascal"
        "text/x-tcl"
        "text/x-tex"
        "text/x-lua"
        "text/x-python"
        "text/x-nix"
        "application/toml"
        "application/x-yaml"
        "application/x-shellscript"
      ];
    in
    {
      services.gvfs.enable = true;

      # Luciole's org.freedesktop.FileManager1 service, so "Show in folder"
      # from other apps opens Luciole rather than Nautilus.
      services.dbus.packages = [ luciole ];

      programs.dconf.enable = true;
      programs.dconf.profiles.user.databases = [
        {
          settings = {
            "org/nemo/list-view" = {
              default-visible-columns = [
                "name"
                "size"
                "mime_type"
                "date_modified"
              ];
              enable-folder-expansion = true;
            };
            "org/nemo/preferences" = {
              default-folder-viewer = "list-view";
              show-hidden-files = true;
              date-format-monospace = true;
              thumbnail-limit = lib.gvariant.mkUint64 (100 * 1024 * 1024);
            };
            "org/nemo/window-state" = {
              sidebar-bookmark-breakpoint = lib.gvariant.mkInt32 0;
              sidebar-width = lib.gvariant.mkInt32 180;
            };
            "org/nemo/preferences/menu-config" = {
              selection-menu-make-link = true;
              selection-menu-copy-to = true;
              selection-menu-move-to = true;
              background-menu-open-in-terminal = false;
              selection-menu-open-in-terminal = false;
            };
            "org/gnome/desktop/interface" = {
              icon-theme = "Papirus-Dark";
              # adw-gtk3-dark is what Noctalia's gtk template also sets via
              # gsettings; keeping them the same stops dconf and the template
              # from fighting on every theme apply. Colours come from the
              # generated gtk-3.0/noctalia.css, not from the theme package.
              gtk-theme = "adw-gtk3-dark";
              color-scheme = "prefer-dark";
            };
          };
        }
      ];

      hjem.users.swin.files = {
        ".local/share/nemo/actions/open-in-terminal.nemo_action".text = ''
          [Nemo Action]
          Name=Open in Terminal
          Comment=Open kitty in this location
          Exec=kitty --directory %F
          Icon-Name=utilities-terminal
          Selection=Any
          Extensions=dir;
        '';
      };

      environment.systemPackages = with pkgs; [
        luciole # default file manager since 2026-12-08
        nautilus # fallback (and insync-nautilus's host)
        nemo-with-extensions
        nemo-fileroller
        file-roller
        webp-pixbuf-loader
        xdg-utils
        papirus-icon-theme
        adw-gtk3
        googleDriveMimeTypes
        gdocOpener
        nvimKitty
        xdg-terminal-exec
        jq
      ];

      # Make kitty the terminal for every `Terminal=true` desktop entry, not just
      # nvim's. GLib's fallback list is compiled into libgio and kitty is not in
      # it — the list runs xdg-terminal-exec, gnome-terminal, mate-terminal,
      # xfce4-terminal, io.elementary.terminal, tilix, konsole, nxterm,
      # color-xterm, rxvt, dtterm, then xterm. `xdg-terminal-exec` is tried
      # first and is the spec's designated hook, so installing it (above) and
      # naming kitty here redirects the whole list at its head.
      environment.etc."xdg/xdg-terminals.list".text = ''
        kitty.desktop
      '';

      xdg.mime.defaultApplications = {
        "inode/directory" = "dev.noctalia.luciole.desktop";
        "application/zip" = "org.gnome.FileRoller.desktop";
        "application/vnd.rar" = "org.gnome.FileRoller.desktop";
        "application/x-7z-compressed" = "org.gnome.FileRoller.desktop";
        "application/x-bzip2-compressed-tar" = "org.gnome.FileRoller.desktop";
        "application/x-tar" = "org.gnome.FileRoller.desktop";
        "application/pdf" = "com.github.xournalpp.xournalpp.desktop";
        "application/x-xopp" = "com.github.xournalpp.xournalpp.desktop";
        "application/x-google-sheets" = "gdoc-opener.desktop";
        "application/x-google-doc" = "gdoc-opener.desktop";
        "application/x-google-slides" = "gdoc-opener.desktop";
        "application/json" = "gdoc-opener.desktop";
      }
      // lib.genAttrs textMimeTypes (_: "nvim-kitty.desktop");
    };
}
