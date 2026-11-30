# Awakened PoE Trade (PoE 1) + Exiled Exchange 2 (PoE 2) — the same Electron
# overlay codebase (EE2 is an APT fork), built from source via one shared
# builder so the Electron version and the uiohook-napi pin live in ONE place.
#
# Why source-built at all: the upstream AppImages bundle their own X11 libs
# that are incompatible with Hyprland's XWayland — uiohook then fails
# ("XkbGetKeyboard failed to locate a valid keyboard") and the price-check
# hotkeys barely register. Building from source lets uiohook-napi link against
# the system X11 libs via the wrapper's LD_LIBRARY_PATH, and we force-pin
# uiohook-napi 1.5.5: 1.5.4's XkbGetKeyboard call is rejected by current
# XWayland; 1.5.5 drops it. APT's own lock has 1.5.5 since 3.29.108, EE2's
# (0.16.3) still has 1.5.4.
#
# Sources are tack pins following release tags (.tack/pins.toml), so
# `tack update` brings new releases. The npm dependencies come from each app's
# package-lock.json through importNpmLock, which checks every package against
# the lock's own integrity hash: no outputHash to refresh when nixpkgs moves
# Node or npm, or when an app releases.
{ inputs, ... }:
let
  mkModule =
    {
      pname,
      pin,
      desktopName,
      comment,
      wmClass,
      homepage,
      extraElectronFlags ? "",
    }:
    { pkgs, lib, ... }:
    let
      electron = pkgs.electron_43; # 42.x went EOL/insecure 2026-11, 41.x 2026-09
      src = inputs.${pin};
      inherit (inputs._meta.${pin}) version;

      # --- npm dependencies ---
      # electron's own install script downloads a binary; the wrapper below
      # runs nixpkgs' electron instead.
      env.ELECTRON_SKIP_BINARY_DOWNLOAD = "1";
      nodeModules =
        args:
        pkgs.importNpmLock.buildNodeModules (
          {
            inherit (pkgs) nodejs;
          }
          // args
        );

      # The renderer installs with its dependencies' scripts (vue-demi picks
      # its Vue build in one), as `npm ci` did.
      rendererModules = nodeModules {
        npmRoot = "${src}/renderer";
        derivationArgs = { inherit env; };
      };

      # main installs without scripts: they are native-module builds and
      # downloads whose results ship prebuilt (uiohook-napi,
      # electron-overlay-window) or aren't used (electron).
      uiohook = {
        version = "1.5.5";
        resolved = "https://registry.npmjs.org/uiohook-napi/-/uiohook-napi-1.5.5.tgz";
        integrity = "sha512-oSlTdnECw2GBfsJPTbBQBeE4v/EXP0EZmX6BJq5nzH/JgFaBE8JpFwEA/kLhiEP7HxQw28FViWiYgdIZzWuuJQ==";
        dependencies."node-gyp-build" = "^4.8.4";
      };
      mainPackage = lib.recursiveUpdate (lib.importJSON "${src}/main/package.json") {
        dependencies."uiohook-napi" = uiohook.version;
      };
      mainLock = lib.recursiveUpdate (lib.importJSON "${src}/main/package-lock.json") {
        packages."".dependencies."uiohook-napi" = uiohook.version;
        packages."node_modules/uiohook-napi" = uiohook;
      };
      mainModules =
        extra:
        nodeModules {
          package = mainPackage;
          packageLock = mainLock;
          derivationArgs = {
            inherit env;
            npmRebuildFlags = "--ignore-scripts";
          }
          // extra;
        };

      builtApp = pkgs.stdenv.mkDerivation {
        pname = "${pname}-built";
        inherit version src;

        nativeBuildInputs = [ pkgs.nodejs ];

        buildPhase = ''
          runHook preBuild
          export HOME=$TMPDIR

          cp -r ${rendererModules}/node_modules renderer/
          chmod -R u+w renderer/node_modules
          cd renderer
          # APT 3.29.108 folded this into `vite build` (a vite plugin) and
          # dropped the script; EE2 still has it as a separate step.
          npm run make-index-files --if-present
          npm run build
          cd ..

          cp -r ${mainModules { }}/node_modules main/
          chmod -R u+w main/node_modules
          echo "${electron}/bin/electron" > main/node_modules/electron/path.txt
          cd main
          npm run build
          cd ..
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p $out
          cp main/dist/main.js main/dist/vision.js $out/
          cp -r renderer/dist $out/renderer
          cp -r ${mainModules { npmInstallFlags = "--omit=dev"; }}/node_modules $out/node_modules
          chmod -R u+w $out/node_modules
          rm -rf $out/node_modules/.bin
          runHook postInstall
        '';

        # The prebuilt *.node binaries find their libraries through the
        # wrapper's LD_LIBRARY_PATH, as before.
        dontFixup = true;
      };

      app = pkgs.stdenv.mkDerivation {
        inherit pname version;

        dontUnpack = true;
        dontConfigure = true;
        dontBuild = true;

        nativeBuildInputs = [ pkgs.makeWrapper ];

        installPhase = ''
          runHook preInstall

          mkdir -p $out/share/${pname} $out/share/applications $out/bin

          cp ${builtApp}/main.js $out/share/${pname}/
          cp ${builtApp}/vision.js $out/share/${pname}/
          cp -r ${builtApp}/renderer/* $out/share/${pname}/
          cp -r ${builtApp}/node_modules $out/share/${pname}/

          echo '{"name":"${pname}","version":"${version}","main":"main.js"}' \
            > $out/share/${pname}/package.json

          cat > $out/share/applications/${pname}.desktop << EOF
          [Desktop Entry]
          Name=${desktopName}
          Comment=${comment}
          Exec=${pname}
          Icon=${pname}
          Type=Application
          Categories=Game;Utility;
          StartupWMClass=${wmClass}
          EOF

          runHook postInstall
        '';

        postFixup = ''
          makeWrapper ${lib.getExe electron} $out/bin/${pname} \
            --add-flags $out/share/${pname} \
            --add-flags "--ozone-platform=x11${extraElectronFlags}" \
            --prefix LD_LIBRARY_PATH : "${
              lib.makeLibraryPath (
                with pkgs;
                [
                  libxtst
                  libxt
                  libxkbcommon
                  libx11
                  libxi
                  libxinerama
                ]
              )
            }"
        '';

        meta = {
          description = "Source-built ${desktopName} with Hyprland/XWayland hotkey fix";
          inherit homepage;
          license = lib.licenses.mit;
          platforms = lib.platforms.linux;
          mainProgram = pname;
        };
      };
    in
    {
      environment.systemPackages = [ app ];
    };
in
{
  flake.nixosModules.awakenedPoeTrade = mkModule {
    pname = "awakened-poe-trade";
    pin = "awakened-poe-trade";
    desktopName = "Awakened PoE Trade";
    comment = "Path of Exile trading macro";
    wmClass = "awakened-poe-trade";
    homepage = "https://github.com/SnosMe/awakened-poe-trade";
  };

  flake.nixosModules.exiledExchange = mkModule {
    pname = "exiled-exchange-2";
    pin = "exiled-exchange-2";
    desktopName = "Exiled Exchange 2";
    comment = "Path of Exile 2 trading macro";
    wmClass = "Exiled Exchange 2";
    homepage = "https://github.com/Kvan7/Exiled-Exchange-2";
    extraElectronFlags = " --enable-transparent-visuals";
  };
}
