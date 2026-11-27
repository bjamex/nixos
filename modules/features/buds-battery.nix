# Bluetooth earbud batteries (Galaxy Buds4 Pro, WF-1000XM4) in the Noctalia bar,
# next to the mouse battery. BlueZ already reads the level over HFP and exposes
# it as org.bluez.Battery1, so no vendor tool is needed — but it's one combined
# figure (no per-bud / case split; that needs Samsung's own SPP protocol) and
# carries no charging state.
#
# Any connected device whose BlueZ icon is audio-* and reports a battery shows
# up; the widget hides when none are connected.
#
# Same layout as logi-battery.nix: plugin, source and bar slot travel together.
# mkOrder 600 lands it after mouse_battery (mkBefore = 500) but before the
# hand-written right-hand group in noctalia.nix (default 1000).
{ ... }:
{
  flake.nixosModules.budsBattery =
    { pkgs, lib, ... }:
    let
      plugins = pkgs.runCommand "noctalia-styx-buds-plugins" { } ''
        mkdir -p $out/buds_battery
        cp ${pluginToml} $out/buds_battery/plugin.toml
        cp ${widgetLuau} $out/buds_battery/widget.luau
      '';

      pluginToml = pkgs.writeText "plugin.toml" ''
        id          = "styx/buds_battery"
        name        = "Earbud battery"
        version     = "1.0.0"
        plugin_api  = 3
        author      = "styx"
        icon        = "headphones"
        description = "Battery level of connected Bluetooth audio devices, via BlueZ."

        [[widget]]
        id    = "battery"
        entry = "widget.luau"
      '';

      # Prints "<pct>\t<alias>" per connected audio device that reports a battery.
      # `bluetoothctl info` shows it as "Battery Percentage: 0x63 (99)".
      query = pkgs.writeShellScript "buds-battery" ''
        bt=${lib.getExe' pkgs.bluez "bluetoothctl"}
        $bt devices Connected | while read -r _ mac _; do
          $bt info "$mac" | ${lib.getExe pkgs.gawk} -F': ' '
            /^\tAlias:/ { n = $2 }
            /^\tIcon:/ { i = $2 }
            /^\tBattery Percentage:/ { p = $0; sub(/.*\(/, "", p); sub(/\).*/, "", p) }
            END { if (i ~ /^audio-/ && p != "") print p "\t" n }'
        done
      '';

      # bluetoothctl answers in well under a second, so this polls far more often
      # than the mouse widget — mostly to notice the buds connecting/disconnecting.
      widgetLuau = pkgs.writeText "widget.luau" ''
        local POLL_MS = 60 * 1000
        local LOW = 15
        local busy = false

        noctalia.setUpdateInterval(POLL_MS)
        barWidget.setGlyph("headphones")

        local function parse(out)
          local devices = {}
          for line in string.gmatch(out, "[^\n]+") do
            local pct, name = string.match(line, "^(%d+)\t(.+)$")
            if pct then
              table.insert(devices, { name = name, pct = tonumber(pct) })
            end
          end
          return devices
        end

        -- "Brett's Buds4 Pro" -> "Buds4 Pro"
        local function short(name)
          return (string.gsub(name, "^.-'s ", ""))
        end

        local function show(devices)
          if #devices == 0 then
            barWidget.setVisible(false)
            return
          end
          local parts, rows, low = {}, {}, false
          for _, d in ipairs(devices) do
            table.insert(parts, short(d.name) .. " " .. d.pct .. "%")
            table.insert(rows, { key = d.name, value = d.pct .. "%" })
            if d.pct <= LOW then
              low = true
            end
          end
          barWidget.setText(table.concat(parts, "  "))
          barWidget.setTooltip(rows)
          if low then
            barWidget.setColor("error")
            barWidget.setGlyphColor("error")
          else
            barWidget.setColor("on_surface")
            barWidget.setGlyphColor("on_surface")
          end
          barWidget.setVisible(true)
        end

        local function refresh()
          if busy then
            return
          end
          busy = true
          noctalia.runAsync("${query} 2>/dev/null", function(result)
            busy = false
            if result.timedOut or result.exitCode ~= 0 then
              noctalia.log("buds-battery failed: exit " .. tostring(result.exitCode))
              return
            end
            show(parse(result.stdout))
          end, 10000)
        end

        function update()
          refresh()
        end

        function onClick()
          refresh()
        end

        refresh()
      '';
    in
    {
      hjem.users.swin.programs.noctalia.settings = {
        plugins = {
          enabled = [ "styx/buds_battery" ];
          source = [
            {
              name = "styx-buds";
              kind = "path";
              location = "${plugins}";
              enabled = true;
            }
          ];
        };

        widget.buds_battery.type = "styx/buds_battery:battery";
        bar.main.end = lib.mkOrder 600 [ "buds_battery" ];
      };
    };
}
