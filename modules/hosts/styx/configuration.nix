# styx — main desktop (RX 9070 XT, dual-boots Windows from its own disk).
# Everything shared with void comes from common.nix; this file holds only what
# is styx-specific.
{ self, ... }:
{
  flake.nixosModules.styxConfiguration =
    { config, pkgs, ... }:
    {
      imports = [
        self.nixosModules.styxHardware
        self.nixosModules.common # shared styx/void desktop foundation
        self.nixosModules.noctalia
        self.nixosModules.logiBattery # mouse battery % in the bar, via openlogi
        self.nixosModules.budsBattery # earbud battery % in the bar, via BlueZ
        self.nixosModules.secureboot # inert until mySecureBoot.enable; see the module header

        # System
        self.nixosModules.virtualisation # libvirt/KVM + virt-manager
        self.nixosModules.nixLd # unpatched binaries (Playwright's Chromium et al)
        self.nixosModules.remoteBuilder # offload builds to the Proxmox builder LXC
        self.nixosModules.insyncNotify # Insync 3.9.10 lost its own notifications
        self.nixosModules.airvpn
        self.nixosModules.tdarrNode # GPU transcode node for the Tdarr server on docker-prod-2
        self.nixosModules.hevcGuard # weekly check of recent encodes for the old VAAPI bugs
        self.nixosModules.pinUpdate # weekly tack update + build of every host, on a branch
        self.nixosModules.localLlm # Bonsai 2.5 27B via llama-server (Vulkan), started on demand
        self.nixosModules.voxtype # hold Pause/Break to dictate into any window (local Whisper)
        self.nixosModules.nanokontrol # KORG nanoKONTROL2 as a desk mixer + media keys

        # Games
        self.nixosModules.beammp # BeamNG.drive multiplayer launcher
        self.nixosModules.rustyPob # rusty-path-of-building (PoE build planner)
        self.nixosModules.awakenedPoeTrade # PoE1 price checker
        self.nixosModules.exiledExchange # PoE2 price checker
        self.nixosModules.scalpel # alternative PoE2 overlay/price checker
        self.nixosModules.wowAddons # daily WoW Forever addon updates from GitHub releases
        self.nixosModules.wowSync # WoW addon settings synced with void (Syncthing)
        self.nixosModules.archon # Warcraft Logs uploader (forever.warcraftlogs.com)

        # Apps
        self.nixosModules.jdownloader # bootstraps upstream jar into ~/.local/share/jdownloader
      ];

      # --- Boot ---
      boot = {
        # 5s so the menu is actually reachable now that Windows is installed on
        # the 850 EVO (S2R4NX0H809823P). Note systemd-boot will NOT list
        # Windows: it only shows entries from its own ESP, and Windows made its
        # own on sda1 rather than borrowing this one. Switch OS from the
        # firmware boot menu (F11); this timeout just stops NixOS booting
        # before you can.
        loader.timeout = 5;
        kernelModules = [
          "igc"
          "snd_usb_audio"
          # Motherboard sensors: CPU and case fan speeds, board temps. The
          # MAG Z690 Tomahawk has a Nuvoton NCT6687, which the in-kernel
          # nct6775 doesn't cover, so it's the out-of-tree nct6687d driver.
          "nct6687"
        ];
        extraModulePackages = [ config.boot.kernelPackages.nct6687d ];
        kernelParams = [ "split_lock_detect=off" ];
      };

      # Secure Boot, so Ricochet is satisfied while NixOS still boots. First
      # switch installs lanzaboote unsigned (autoGenerateKeys sets
      # allowUnsigned); the keys appear on the next boot and a second rebuild
      # signs. Full ceremony in features/secureboot.nix.
      mySecureBoot.enable = true;

      # --- Networking ---
      networking.hostName = "styx";

      # --- Locale & Time ---
      # Windows writes local time to the RTC; NixOS assumes UTC. Without this
      # each OS drags the clock 10 hours (Australia/Brisbane) whenever you
      # switch, and NixOS then re-fights it via NTP. Host-only, not in
      # common.nix, because void has no Windows install to appease.
      time.hardwareClockInLocalTime = true;
      i18n.supportedLocales = [
        "C.UTF-8/UTF-8"
        "en_AU.UTF-8/UTF-8"
        "en_GB.UTF-8/UTF-8"
        "en_US.UTF-8/UTF-8"
      ];

      # --- Hardware ---
      hardware.amdgpu.initrd.enable = true;

      # Fan curves (GUI + daemon). Drives the board headers through the
      # nct6687 driver above. Setting a curve in it takes that header off the
      # BIOS Smart Fan curve; the BIOS curve applies again on the next boot
      # until coolercontrold starts.
      programs.coolercontrol.enable = true;

      # --- Printing ---
      # The T3100 cannot render PDF — its IPP document-format-supported is only
      # {octet-stream, pwg-raster, urf, jpeg}. But `model = "everywhere"` makes
      # cups-filters' `driverless` generate a PPD whose sole rule is
      #   *cupsFilter2: "application/vnd.cups-pdf application/pdf 0 -"
      # i.e. hand the printer raw PDF. It accepts that as octet-stream (its
      # default format, which matches anything), fails to parse it, and reports
      # completed-successfully with job-impressions-completed = 0 — a silent
      # no-op with no error anywhere. Ship a corrected copy of that same PPD
      # with a real raster chain (PDF -> pdftoraster -> rastertopwg -> URF).
      services.printing.drivers = [
        (pkgs.runCommand "epson-sc-t3100-urf-ppd" { } ''
          mkdir -p $out/share/cups/model
          cp ${./epson-sc-t3100-urf.ppd} $out/share/cups/model/epson-sc-t3100-urf.ppd
        '')
      ];
      hardware.printers = {
        ensureDefaultPrinter = "EPSON_SC_T3100_Series";
        ensurePrinters = [
          {
            name = "EPSON_SC_T3100_Series";
            location = "Local";
            deviceUri = "dnssd://EPSON%20SC-T3100%20Series._ipp._tcp.local/?uuid=cfe92100-67c4-11d4-a45f-9caed3d3a501";
            model = "epson-sc-t3100-urf.ppd";
            ppdOptions.InputSlot = "Rear";
          }
        ];
      };

      # --- Services ---
      services.ratbagd.enable = true;

      # Enrolling custom Secure Boot keys meant clearing the factory variables,
      # which took dbx (431 revoked signatures) with it — sbctl enrolls PK, KEK
      # and db but not dbx. fwupd ships the UEFI revocation list as an ordinary
      # device update, so `fwupdmgr get-updates` can put it back. Enabling the
      # service applies nothing on its own; updates are still opt-in per run.
      services.fwupd.enable = true;

      systemd.user.services.dbus-broker.serviceConfig = {
        ExecReload = "${pkgs.coreutils}/bin/true";
        TimeoutReloadSec = "5";
      };

      # Insync's sync root. drive/ and sharedwithme/ hold nothing, so watching
      # share/ covers every folder that actually receives files.
      insyncNotify.paths = [ "/mnt/nvme3/share" ];

      # --- Users ---
      # Base user + shared groups come from common.nix; these merge on top.
      users.users.swin.extraGroups = [
        "input"
        "ratbagd"
      ];

      # --- Desktop ---
      myHyprland = {
        monitorLua = ''hl.monitor({ output = "desc:GIGA-BYTE TECHNOLOGY CO. LTD. M27Q", mode = "2560x1440@143.856", position = "0x0", scale = 1 })'';
        autoSuspend = false;
        idleLock = false;
      };

      # --- Packages (styx-only; shared set lives in common.nix) ---

      # fastmcp 3.4.7 (mcp-nixos's MCP framework) fails one of its ~5.8k tests
      # under nixpkgs 2026-12-28: test_storage_data_structure expects the OAuth
      # proxy's stored client record without the new `issuer` key. A test
      # fixture lagging the code, not a runtime bug, so skip just that test.
      # Drop this once nixpkgs carries a fastmcp that passes it.
      nixpkgs.overlays = [
        (_: prev: {
          pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
            (_: pyprev: {
              fastmcp = pyprev.fastmcp.overridePythonAttrs (old: {
                disabledTests = (old.disabledTests or [ ]) ++ [ "test_storage_data_structure" ];
              });
            })
          ];
        })
      ];

      environment.systemPackages = with pkgs; [
        # Shell utilities
        unzip
        lm_sensors # `sensors`: CPU temps and, via nct6687, fan speeds

        # Mouse
        piper
        solaar

        # Terminal & System
        nvtop

        # Internet & Communication
        mcp-nixos
        teams-for-linux

        # Media & Creative
        blender
        kdePackages.kdenlive

        # Productivity
        simple-scan

      ];

      # --- Storage ---
      fileSystems = {
        "/mnt/nvme0" = {
          device = "/dev/disk/by-uuid/6ab3631f-5d79-466e-a9fe-10aaddf7ce6e";
          fsType = "ext4";
          options = [ "nofail" ];
        };
        "/mnt/nvme2" = {
          device = "/dev/disk/by-uuid/eba90478-2582-4260-b65d-70cb4ffa1352";
          fsType = "ext4";
          options = [ "nofail" ];
        };
        "/mnt/nvme3" = {
          device = "/dev/disk/by-uuid/3a71adec-87f1-430e-a3e3-9f1dd30e9b50";
          fsType = "ext4";
          options = [ "nofail" ];
        };
      };

      system.stateVersion = "25.11";
    };
}
