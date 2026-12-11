# MailCraft (github.com/UCSLabs/mailcraft): a pure-Rust mail, calendar,
# contacts and tasks client for Microsoft 365, Outlook.com and IMAP. Public
# beta. Not one of storytold's Crafting Apps (craft-apps.nix), just the same
# naming, so it gets its own module.
#
# Not in nixpkgs. Taken from upstream's release tarball: like the Craft apps,
# the binaries only link libc/libm/libgcc_s and dlopen() the windowing, GPU
# and D-Bus libs, so it's autoPatchelf plus an LD_LIBRARY_PATH wrapper.
# libdbus reaches the file-chooser portal and the Secret Service keyring
# (where it keeps account credentials).
#
# To update: bump `version`, then convert the tarball's line from the
# release's SHA256SUMS.txt with `nix hash to-sri --type sha256 <hex>`.
{ ... }:
{
  flake.nixosModules.mailcraft =
    { pkgs, lib, ... }:
    let
      runtimeLibs = with pkgs; [
        dbus
        libglvnd
        libxkbcommon
        wayland
        libx11
        libxcb
        libxcursor
        libxi
        libxrandr
        vulkan-loader
      ];

      mailcraft = pkgs.stdenv.mkDerivation rec {
        pname = "mailcraft";
        version = "0.17.0";
        src = pkgs.fetchurl {
          url = "https://github.com/UCSLabs/mailcraft/releases/download/v${version}/mailcraft-${version}-linux-x86_64.tar.gz";
          hash = "sha256-4L79NlejnvqmReAQR5oLuXzpXeVrjpRHArgmLFV4nWw=";
        };

        nativeBuildInputs = with pkgs; [
          autoPatchelfHook
          makeWrapper
        ];
        buildInputs = [ pkgs.stdenv.cc.cc.lib ];

        # The app plus mailcraft-cli, with the desktop entry, icons, MIME
        # types and AppStream metadata.
        installPhase = ''
          runHook preInstall
          mkdir -p $out
          cp -r bin share $out/
          runHook postInstall
        '';

        postFixup = ''
          for bin in $out/bin/*; do
            wrapProgram "$bin" --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}"
          done
        '';

        meta.mainProgram = "mailcraft";
      };
    in
    {
      environment.systemPackages = [ mailcraft ];
    };
}
