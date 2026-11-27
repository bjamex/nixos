# Local LLM: PrismML's Ternary Bonsai 2.5 27B (Qwen3.8 27B, ternary-quantised)
# served by llama.cpp's llama-server over Vulkan on the RX 9070 XT, with an
# OpenAI-compatible API at http://127.0.0.1:8085/v1.
#
# Not started at boot, so the ~10 GB of VRAM stays free for games:
# `sudo systemctl start llama-cpp` / `stop`. Logs: `journalctl -u llama-cpp`.
#
# The model is the stock-llama.cpp `Q2_0` file. It needs llama.cpp b11556+ (the
# Hadamard activation runtime); older builds load it silently and emit garbage,
# so check `llama-server --version` after a nixpkgs bump that downgrades it.
# The smaller PTQ1_0 / PQ2_0 files and the built-in MTP draft head need
# PrismML's llama.cpp fork and aren't used here. Download / update:
#   curl -fL -o /mnt/nvme0/models/Ternary-Bonsai-2.5-27B-Q2_0.gguf \
#     https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/main/Ternary-Bonsai-2.5-27B-Q2_0.gguf
# It lives on nvme0 because / is nearly full.
#
# `opencode` is wrapped with OPENCODE_CONFIG pointing at a Bonsai provider, so
# it reads/edits files in the directory it's started in using the local model.
# OpenCode merges that file over ~/.config/opencode/opencode.json, which stays
# imperative (SolidCraft writes its MCP entry there). OpenCode 2.x ignores the
# legacy config.json next to it.
{ ... }:
{
  flake.nixosModules.localLlm =
    { pkgs, lib, ... }:
    let
      model = "/mnt/nvme0/models/Ternary-Bonsai-2.5-27B-Q2_0.gguf";
      port = 8085;

      # --- OpenCode ---
      opencodeConfig = pkgs.writeText "opencode-bonsai.json" (
        builtins.toJSON {
          "$schema" = "https://opencode.ai/config.json";
          provider.llama-cpp = {
            npm = "@ai-sdk/openai-compatible";
            name = "llama.cpp (local)";
            options.baseURL = "http://127.0.0.1:${toString port}/v1";
            models."bonsai-2.5-27b" = {
              name = "Bonsai 2.5 27B";
              tool_call = true;
              reasoning = true;
              limit = {
                context = 65536;
                output = 16384;
              };
              # Text-only: the vision mmproj isn't loaded. OpenCode 2.x
              # otherwise assumes image input.
              capabilities.input = [ "text" ];
            };
          };
          model = "llama-cpp/bonsai-2.5-27b";
        }
      );

      opencode = pkgs.symlinkJoin {
        name = "opencode-bonsai";
        paths = [ pkgs.opencode ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/opencode --set-default OPENCODE_CONFIG ${opencodeConfig}
        '';
      };
    in
    {
      environment.systemPackages = [ opencode ];

      services.llama-cpp = {
        enable = true;
        package = pkgs.llama-cpp.override { vulkanSupport = true; };
        settings = {
          inherit model port;
          n-gpu-layers = 99;
          flash-attn = "on";
          # 64K context with a q8_0 KV cache is ~2 GiB on top of the 7.7 GB
          # weights; FP16 KV would double that. -np 1: one slot, no per-slot
          # cache copies.
          ctx-size = 65536;
          cache-type-k = "q8_0";
          cache-type-v = "q8_0";
          parallel = 1;
          # Model card sampling. llama.cpp's default min-p 0.05 must be zeroed.
          temp = 1.0;
          top-p = 0.95;
          top-k = 20;
          min-p = 0;
          # Chat template from the GGUF, needed for tool calls.
          jinja = true;
        };
      };

      systemd.services.llama-cpp = {
        wantedBy = lib.mkForce [ ];
        # /mnt/nvme0 is a nofail mount.
        unitConfig.RequiresMountsFor = [ model ];
        # The upstream 5 min restart delay hides a bad flag for ages.
        serviceConfig.RestartSec = lib.mkForce 10;
      };
    };
}
