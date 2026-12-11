# Archon App: Warcraft Logs' uploader (it replaced the old Warcraft Logs
# Uploader in June 2026). WoW Forever logs go to forever.warcraftlogs.com.
# Not in nixpkgs, so it's wrapped from the release AppImage.
#
# In the app, point it at the Forever client's log folder:
#   ~/.local/share/Steam/steamapps/compatdata/3506403809/pfx/drive_c/
#     Program Files (x86)/World of Warcraft/_forever_/Logs
# The game only writes WoWCombatLog-*.txt while combat logging is on
# (/combatlog, or Advanced Combat Logging in System > Network).
#
# The app's own auto-updater can't replace a file in the Nix store; updates
# come from here. To update: bump `version`, then take the new sha512 from
# the release's latest-linux.yml (it's already base64, so the hash is
# "sha512-" + that value).
{ ... }:
{
  flake.nixosModules.archon =
    { pkgs, ... }:
    let
      pname = "archon";
      version = "9.7.44";

      src = pkgs.fetchurl {
        url = "https://github.com/RPGLogs/Uploaders-archon/releases/download/v${version}/archon-v${version}.AppImage";
        hash = "sha512-4kWlv/mbg6TKyWVKmGfpFgCOCikOcZajBpe1DOCi1MPzRpeq8Fg2BsK19CTvW6GZBC+e1xN+JAHF+eZnolcv+Q==";
      };
      base = pkgs.appimageTools.wrapType2 { inherit pname version src; };
      # wrapType2 leaves out the AppImage's icon
      contents = pkgs.appimageTools.extract { inherit pname version src; };

      archon = pkgs.symlinkJoin {
        name = pname;
        paths = [ base ];
        postBuild = ''
          install -Dm644 ${contents}/usr/share/icons/hicolor/512x512/apps/archon.png \
            $out/share/icons/hicolor/512x512/apps/archon.png
          mkdir -p $out/share/applications
          cat > $out/share/applications/${pname}.desktop << 'EOF'
          [Desktop Entry]
          Name=Archon (Warcraft Logs)
          Comment=Upload WoW combat logs to Warcraft Logs
          Exec=${pname}
          Icon=${pname}
          Type=Application
          Categories=Game;Utility;
          StartupWMClass=Archon App
          EOF
        '';
      };
    in
    {
      environment.systemPackages = [ archon ];
    };
}
