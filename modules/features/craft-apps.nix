# The ArtCraft "Crafting Apps" (github.com/storytold) — clean-room, pure-Rust
# takes on the Adobe and Office suites: PhotoCraft (Photoshop), VectorCraft
# (Illustrator), FilmCraft (Premiere Pro), EffectCraft (After Effects),
# DesignCraft (InDesign), PDFCraft (Acrobat), CadCraft (AutoCAD), WordCraft
# (Word), GridCraft (Excel), DeckCraft (PowerPoint) and SoundCraft (Pro Tools;
# pre-alpha as of 2026-12, nixpkgs on 0.20.1). LightCraft (Lightroom)
# is in lightcraft.nix — it's the only one with a flake, so it's source-built
# from that instead.
#
# Each app comes from one source only, whichever is newer: two copies of the
# same app in systemPackages collide in the system profile and one silently
# wins. As of 2026-12-08 nixpkgs carries most of the suite, ahead of the
# AppImages pinned here for PhotoCraft/VectorCraft/FilmCraft; PDFCraft's
# AppImage is still ahead of nixpkgs, and EffectCraft/DesignCraft aren't in
# nixpkgs. When nixpkgs catches up on an AppImage one, move it to the nixpkgs
# list.
#
# The AppImage ones are unpacked from their GitHub release AppImage. Not run
# through appimageTools.wrapType2: the binaries
# only link libc/libm/libgcc_s and dlopen() the windowing/GPU libs, so it's
# autoPatchelf + an LD_LIBRARY_PATH wrapper — the same thing upstream's own
# LightCraft package.nix does. That skips the bwrap FHS env, and skips the
# AppRun script that copies .desktop files and icons into ~/.local/share.
#
# To update one: bump its `version`, then take the new hash from the release's
# SHA256SUMS.txt (`nix hash to-sri --type sha256 <hex>`), or set lib.fakeHash
# and copy the "got:" from the build error.
{ ... }:
{
  flake.nixosModules.craftApps =
    { pkgs, ... }:
    let
      # Opened at run time with dlopen(): winit loads xkbcommon/wayland/X11,
      # wgpu the Vulkan loader (which finds the drivers in /run/opengl-driver),
      # and rfd libdbus to reach the file-chooser portal — without it every
      # Open/Import dialog silently does nothing (it falls back to zenity).
      runtimeLibs = with pkgs; [
        dbus
        libxkbcommon
        wayland
        libx11
        libxcb
        libxcursor
        libxi
        libxrandr
        vulkan-loader
      ];

      mkCraftApp =
        {
          pname,
          version,
          hash,
        }:
        pkgs.stdenv.mkDerivation {
          inherit pname version;

          src = pkgs.appimageTools.extract {
            inherit pname version;
            src = pkgs.fetchurl {
              url = "https://github.com/storytold/${pname}/releases/download/v${version}/${pname}-${version}-linux-x86_64.AppImage";
              inherit hash;
            };
          };

          nativeBuildInputs = with pkgs; [
            autoPatchelfHook
            makeWrapper
          ];
          # libgcc_s for all; ALSA is linked directly by the apps with audio
          # (EffectCraft, FilmCraft, SoundCraft) — autoPatchelf only adds what
          # each needs.
          buildInputs = [
            pkgs.stdenv.cc.cc.lib
            pkgs.alsa-lib
          ];

          # The app plus its `-cli` (headless renderer / MCP server), with the
          # desktop entry, hicolor icons, MIME types and AppStream metadata.
          installPhase = ''
            runHook preInstall
            mkdir -p $out
            cp -r usr/bin usr/share $out/
            runHook postInstall
          '';

          postFixup = ''
            for bin in $out/bin/*; do
              wrapProgram "$bin" --prefix LD_LIBRARY_PATH : "${pkgs.lib.makeLibraryPath runtimeLibs}"
            done
          '';

          meta.mainProgram = pname;
        };
    in
    {
      # --- From nixpkgs ---
      environment.systemPackages =
        (with pkgs; [
          photocraft
          # nixpkgs' postPatch turns the update check off by replacing
          # set_startup_update_check(true), but 0.25.1's source has (!nightly)
          # and the build fails (2026-12-11). Once nixpkgs fixes its pattern
          # this replace matches nothing and can go.
          (vectorcraft.overrideAttrs (old: {
            postPatch =
              builtins.replaceStrings
                [ "app.set_startup_update_check(true);" ]
                [ "app.set_startup_update_check(!nightly);" ]
                old.postPatch;
          }))
          filmcraft
          cadcraft
          wordcraft
          gridcraft
          deckcraft
        ])

        # --- From release AppImages (not in nixpkgs, or nixpkgs behind) ---
        ++ map mkCraftApp [
          {
            pname = "effectcraft";
            version = "0.26.0";
            hash = "sha256-NLs6oo4HrZEGUTN7VkiNjyMeXo/GQ9pmeCeeZgeyXos=";
          }
          {
            pname = "designcraft";
            version = "0.22.0";
            hash = "sha256-+EjUZ+RixAjcqxZtcPTBtKhHzA0pdeWTRB8D11Kn76Q=";
          }
          {
            pname = "pdfcraft";
            version = "0.23.2";
            hash = "sha256-jZL9p9L20MYct1PwJUVBl6X0ttD+kPps6If9Kgp6VFk=";
          }
          {
            pname = "soundcraft";
            version = "0.21.0";
            hash = "sha256-JoRKKPuQoEkbnRcKnULBAvdb4tIzQTCbZnof1FzvYhA=";
          }
        ];
    };
}
