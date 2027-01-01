# Reusable SecretSpec wiring for services (oci-containers and native).
#
# SecretSpec (https://secretspec.dev) keeps the *declaration* of required
# secrets in the repo (`secretspec.toml`, non-secret: names + descriptions)
# while the *values* live in a provider backend, never committed. This module
# turns that into per-service systemd glue: for each consuming unit it creates
# a `secretspec-<unit>` oneshot, ordered *before* that unit, which resolves the
# secrets the unit needs into a root-only env file. The consuming unit then
# loads that file via `environmentFiles` (oci-containers, podman `--env-file`)
# or `environmentFile`/`EnvironmentFile` (native services).
#
# A separate oneshot (rather than an ExecStartPre on the unit itself) is used
# so the env file exists *before* the consumer starts — native services read
# `EnvironmentFile=` for every Exec* line, so an in-unit ExecStartPre would run
# before its own file existed.
#
# See docs/hades-roadmap.md (Phases 3-4) for the migration workflow.
{ ... }:
{
  flake.nixosModules.secretspec =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.secretspec;
      # /etc copy so the headless box can run `secretspec set`/`check` and the
      # automation can find the spec without a flake checkout present.
      specFile = "/etc/secretspec.toml";
      isDotenv = lib.hasPrefix "dotenv:" cfg.provider;
      dotenvPath = lib.removePrefix "dotenv:" cfg.provider;
    in
    {
      options.services.secretspec = {
        provider = lib.mkOption {
          type = lib.types.str;
          default = "dotenv:/var/lib/secretspec/secrets.env";
          example = "gcsm://my-project";
          description = ''
            SecretSpec provider used to resolve secret values at runtime.

            Defaults to a root-only dotenv file placed on the host out-of-band
            (never committed). The `keyring` provider is deliberately NOT the
            default: on Linux it uses the D-Bus Secret Service, which needs an
            unlocked keyring / graphical session and is impractical for a
            headless systemd service running as root. Override per-host for a
            managed backend (e.g. `gcsm://<project>` for Google Cloud Secret
            Manager, `vault://…`, `onepassword://…`).
          '';
        };

        providerEnvironment = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          example = {
            GOOGLE_APPLICATION_CREDENTIALS = "/var/lib/secretspec/gcp-sa.json";
          };
          description = ''
            Extra environment variables exported before `secretspec` runs, for
            provider auth. Values are non-secret (paths, endpoints) — the actual
            credential (e.g. the GPG key, or a cloud key file) lives at the
            referenced path on the host, out-of-band and never committed.
          '';
        };

        providerPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          example = lib.literalExpression "[ pkgs.pass pkgs.gnupg ]";
          description = ''
            Packages added to the resolver's PATH. Some providers shell out to
            external tools — e.g. the `pass` provider needs `pass` (which needs
            `gnupg`) on PATH, which a bare systemd unit doesn't provide.
          '';
        };

        secrets = lib.mkOption {
          default = { };
          description = ''
            Map of consuming systemd unit name (e.g. "caddy" or
            "podman-uptime-kuma") -> secret wiring. Each entry creates a
            `secretspec-<unit>` oneshot, ordered before the unit, that resolves
            the declared secrets whose env names start with `prefix` into the
            root-only file at `.envFile`. Point the unit's `environmentFiles`
            (oci) or `environmentFile` (native) at that path.
          '';
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }:
              {
                options = {
                  prefix = lib.mkOption {
                    type = lib.types.str;
                    example = "ADGUARD_";
                    description = "Only secrets whose env name starts with this prefix are written to the env file.";
                  };
                  envFile = lib.mkOption {
                    type = lib.types.str;
                    readOnly = true;
                    default = "/run/secretspec/${name}.env";
                    description = "Resolved env-file path; set the unit's `environmentFiles`/`environmentFile` to this.";
                  };
                };
              }
            )
          );
        };
      };

      config = lib.mkIf (cfg.secrets != { }) {
        # CLI on the box for `secretspec set` / `check` / `audit`.
        environment.systemPackages = [ pkgs.secretspec ];
        environment.etc."secretspec.toml".source = ../../secretspec.toml;

        # Root-only state dir for provider bootstrap material (the dotenv values
        # file, or the GCP service-account key, etc.). Always created; for a
        # dotenv provider pointed elsewhere, also create that directory.
        systemd.tmpfiles.rules = lib.unique (
          [ "d /var/lib/secretspec 0700 root root - -" ]
          ++ lib.optional isDotenv "d ${builtins.dirOf dotenvPath} 0700 root root - -"
        );

        systemd.services = lib.mapAttrs' (
          unit: opts:
          let
            resolve = pkgs.writeShellScript "secretspec-resolve-${unit}" ''
              set -euo pipefail
              umask 077
              mkdir -p /run/secretspec
              export SECRETSPEC_FILE=${specFile}
              export SECRETSPEC_REASON="systemd unit ${unit}"
              ${lib.concatStringsSep "\n" (
                lib.mapAttrsToList (n: v: "export ${n}=${lib.escapeShellArg v}") cfg.providerEnvironment
              )}
              # NUL-separated, so a value can't pass itself off as the next
              # variable. An EnvironmentFile holds one line per variable: a
              # multi-line value (a PEM) would silently keep only its first
              # line, so refuse it instead.
              out=${opts.envFile}.tmp
              trap 'rm -f "$out"' EXIT
              : >"$out"
              ${pkgs.secretspec}/bin/secretspec run --provider ${lib.escapeShellArg cfg.provider} -- \
                ${pkgs.coreutils}/bin/env -0 |
                while IFS= read -r -d "" kv; do
                  name=''${kv%%=*}
                  [[ $name =~ ^${opts.prefix}[A-Za-z0-9_]*$ ]] || continue
                  value=''${kv#*=}
                  if [[ $value == *$'\n'* ]]; then
                    echo "secretspec: $name for ${unit} spans several lines; an EnvironmentFile can't hold that" >&2
                    exit 1
                  fi
                  printf '%s=%s\n' "$name" "$value" >>"$out"
                done
              mv "$out" ${opts.envFile}
            '';
          in
          lib.nameValuePair "secretspec-${unit}" {
            description = "Resolve SecretSpec secrets for ${unit}.service";
            # Tools some providers shell out to (e.g. pass/gnupg).
            path = cfg.providerPackages;
            # Remote providers (Vault, cloud SMs, …) need the network up first;
            # harmless for local providers like pass.
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
            # Run before, and be required by, the consuming unit — so its env
            # file exists before it starts and it fails loudly if a secret is
            # missing.
            before = [ "${unit}.service" ];
            requiredBy = [ "${unit}.service" ];
            # RemainAfterExit keeps this "active" after one run, so without
            # partOf a `systemctl restart ${unit}` (say after `secretspec set`)
            # reused the old env file. partOf restarts this with the unit, and
            # `before` still runs it first.
            partOf = [ "${unit}.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = resolve;
            };
          }
        ) cfg.secrets;
      };
    };
}
