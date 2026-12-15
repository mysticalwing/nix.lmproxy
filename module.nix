# NixOS module for the LM / Apex secure router client in mixed-port-only mode.
#
# The vendor binary is static Go and does not use procd/UCI/LuCI. Its only
# OpenWrt dependencies are hard-coded paths:
#   /etc/rc.common and /etc/init.d/<svc>  -- firewall action
#   /usr/share/<pkg>/geodata               -- pinned public geodata
#   /tmp/<pkg>/control.sock                -- root-only headless control socket
#   /etc/apex_<svc>/oss-addresses.v1       -- sealed OSS address cache
# This module provides the OpenWrt shims, installs those paths, runs the daemon
# under systemd, and exposes only its HTTP/SOCKS mixed proxy port. Transparent
# proxying and DNS hijacking are always disabled; use a rule-based router proxy
# (for example mihomo) in front of the mixed port.
#
# Three measured runtime requirements:
#   1. /tmp must be tmpfs and the runtime directory root-owned 0700.
#   2. The geodata files must be at /usr/share/<pkg>/geodata/.
#   3. No disk swap; no zram writeback; RLIMIT_CORE=0 and PR_SET_DUMPABLE=0.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.lmproxy;
  compat = import ./compat.nix;

  # Hard-coded constants in the vendor binary, declared in compat.nix. The
  # package name uses hyphens and the service/init script name uses underscores.
  svc = compat.service;
  pkg = compat.package;
  runDir = pkg;
in
{
  options.services.lmproxy = {
    enable = lib.mkEnableOption "the LM / Apex secure router client";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Prebuilt lmproxy package. Takes precedence over vendorSource and
        vendorPackage.
      '';
    };

    vendorPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Concrete vendor OpenWrt APK as a store path or derivation. Its
        metadata is verified against compat.nix when package is null.
      '';
    };

    vendorSource = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options = {
          url = lib.mkOption { type = lib.types.str; };
          hash = lib.mkOption { type = lib.types.str; };
          version = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
          apkName = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
        };
      });
      default = null;
      description = ''
        Vendor APK fetched at build time by URL + SHA-256, typically from a
        lock file written by lmproxy-vendor-lock:
        `vendorSource = import ./lmproxy-vendor.nix;`.
      '';
    };

    allowLan = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Listen on all interfaces instead of loopback only. Leave false when a
        local rule-based proxy consumes the mixed port. If enabled for LAN
        clients, open mixedPort in the NixOS firewall explicitly.
      '';
    };

    dnsMode = lib.mkOption {
      type = lib.types.enum [
        "fake-ip"
        "redir-host"
      ];
      default = "fake-ip";
      description = "Initial DNS mode exposed through the uci shim.";
    };

    mixedPort = lib.mkOption {
      type = lib.types.port;
      default = 53660;
      description = "HTTP/SOCKS mixed proxy port.";
    };

    apiPort = lib.mkOption {
      type = lib.types.port;
      default = 53664;
      description = "Vendor controller API port.";
    };

    preferredGroup = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Entry in selectorGroup to restore after an automatic re-login.
        null leaves the vendor default untouched.
      '';
    };

    selectorGroup = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Vendor selector group name used with preferredGroup.";
    };

    accountFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Optional path to a JSON file with {"email":"...","password":"..."}.
        When set, lmproxy-session logs in again after a daemon restart and
        starts the proxy; the file is read by the session unit, never by the
        daemon or placed in argv.
      '';
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "1G";
      description = "Memory limit for the vendor client cgroup.";
    };

    autoUpdate = {
      enable = lib.mkEnableOption ''
        periodic vendor APK lock updates: select the newest compatible
        apk-v* release, update the lock file and run nixos-rebuild'';
      flake = lib.mkOption {
        type = lib.types.str;
        default = "/etc/nixos";
        description = "Flake URI/path of the NixOS configuration importing nix-lmproxy.";
      };
      hostname = lib.mkOption {
        type = lib.types.str;
        default = config.networking.hostname;
        description = "NixOS configuration name used with --flake <flake>#<hostname>.";
      };
      lockFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Vendor lock file written by lmproxy-vendor-lock and imported as
          services.lmproxy.vendorSource. Defaults to
          <flake>/lmproxy-vendor.nix.
        '';
      };
      repo = lib.mkOption {
        type = lib.types.str;
        default = "mysticalwing/nix.lmproxy";
        description = "GitHub OWNER/REPO that hosts apk-v* releases.";
      };
      dates = lib.mkOption {
        type = lib.types.str;
        default = "daily";
        description = "systemd OnCalendar schedule for vendor updates.";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion =
            !cfg.enable || cfg.package != null || cfg.vendorPackage != null || cfg.vendorSource != null;
          message = "services.lmproxy.enable requires services.lmproxy.package, vendorPackage or vendorSource.";
        }
        {
          assertion = !cfg.enable || cfg.preferredGroup == null || cfg.selectorGroup != "";
          message = "services.lmproxy.preferredGroup requires services.lmproxy.selectorGroup.";
        }
      ];
    }

    (lib.mkIf cfg.enable (
      let
        vendorApk =
          if cfg.vendorPackage != null then
            cfg.vendorPackage
          else if cfg.vendorSource != null then
            pkgs.fetchurl {
              url = cfg.vendorSource.url;
              sha256 = cfg.vendorSource.hash;
            }
          else
            null;

        lmproxyPkg =
          if cfg.package != null then
            cfg.package
          else if vendorApk != null then
            pkgs.callPackage ./package.nix { inherit vendorApk; }
          else
            throw "services.lmproxy.enable requires services.lmproxy.package, vendorPackage or vendorSource";

        autoUpdateLockFile =
          if cfg.autoUpdate.lockFile != null then
            cfg.autoUpdate.lockFile
          else
            "${cfg.autoUpdate.flake}/lmproxy-vendor.nix";

        vendorUpdateScript = pkgs.writeShellScript "lmproxy-vendor-update" ''
          set -euo pipefail
          export HOME=/root

          rc=0
          ${pkgs.python3}/bin/python3 ${./scripts/update-vendor-lock.py} \
            --repo ${lib.escapeShellArg cfg.autoUpdate.repo} \
            --lock-file ${lib.escapeShellArg autoUpdateLockFile} \
            --package ${lib.escapeShellArg compat.package} \
            --min-version ${lib.escapeShellArg compat.minVersion} \
            || rc=$?
          if [ "$rc" -eq 10 ]; then
            exit 0
          fi
          if [ "$rc" -ne 0 ]; then
            exit "$rc"
          fi

          lock=${lib.escapeShellArg autoUpdateLockFile}
          if command -v git >/dev/null 2>&1; then
            parent=$(dirname "$lock")
            if git -C "$parent" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
              top=$(git -C "$parent" rev-parse --show-toplevel)
              rel=$(realpath --relative-to="$top" "$lock")
              git -C "$top" add -f -- "$rel" || true
            fi
          fi

          ${config.system.build.nixos-rebuild}/bin/nixos-rebuild switch \
            --flake ${lib.escapeShellArg "${cfg.autoUpdate.flake}#${cfg.autoUpdate.hostname}"}
        '';

        preferredAssign =
          "want="
          + (if cfg.preferredGroup == null then "" else lib.escapeShellArg cfg.preferredGroup);

        # Minimal OpenWrt /etc/rc.common shim: systemd owns the daemon, so the
        # procd_* calls in start_service are never needed here; the vendor
        # binary only calls the firewall/clear_firewall actions.
        rcCommon = pkgs.writeText "openwrt-rc.common" ''
          initscript="$1"
          action="''${2:-start}"
          shift 2

          procd_open_instance() { :; }
          procd_close_instance() { :; }
          procd_set_param() { :; }
          procd_add_reload_trigger() { :; }
          procd_running() { pidof "''${initscript##*/}" >/dev/null 2>&1; }
          procd_send_signal() { pkill -"''${3:-USR1}" -f "$1" 2>/dev/null || true; }

          . "$initscript" || exit 1
          "$action" "$@"
        '';

        # UCI shim for the vendor binary and its init script. Transparent proxy
        # and DNS hijack are always 0, so the vendor firewall hook is a no-op.
        # Unknown keys fail so the vendor code keeps its built-in defaults.
        uciShim = pkgs.writeShellScript "uci" ''
          if [ "$1" = "-q" ]; then shift; fi
          [ "$1" = "get" ] || exit 1
          case "$2" in
            ${svc}.config.transparent_proxy) printf '0\n' ;;
            ${svc}.config.dns_hijack) printf '0\n' ;;
            ${svc}.config.dns_mode) printf '%s\n' ${lib.escapeShellArg cfg.dnsMode} ;;
            ${svc}.config.allow_lan) printf '%s\n' "${if cfg.allowLan then "1" else "0"}" ;;
            ${svc}.config.mixed_port) printf '%s\n' "${toString cfg.mixedPort}" ;;
            ${svc}.config.api_port) printf '%s\n' "${toString cfg.apiPort}" ;;
            ${svc}.config.tproxy_port) printf '53662\n' ;;
            ${svc}.config.dns_port) printf '53663\n' ;;
            ${svc}.config.redir_port) printf '53661\n' ;;
            *) exit 1 ;;
          esac
          exit 0
        '';

        # Kept for the vendor capability probe; transparent mode is disabled so
        # no firewall rules are written.
        fw4Shim = pkgs.writeShellScript "fw4" ''
          echo "lmproxy: fw4 shim invoked ($*) - rules are not written here" >&2
          exit 0
        '';

        shims = pkgs.runCommand "lmproxy-openwrt-shims" { } ''
          mkdir -p "$out/bin"
          ln -s ${uciShim} "$out/bin/uci"
          ln -s ${fw4Shim} "$out/bin/fw4"
        '';
      in
      {
        boot.tmp.useTmpfs = true;

        environment.systemPackages = [ lmproxyPkg ];

        environment.etc = {
          "rc.common".source = rcCommon;
          "init.d/${svc}".source = "${lmproxyPkg}/etc/init.d/${svc}";
        };

        systemd.tmpfiles.rules = [
          "d /usr/share 0755 root root -"
          "L+ /usr/share/${pkg} - - - - ${lmproxyPkg}/share/${pkg}"
          "d /etc/apex_ua_net_lmcl_82bf42b23026 0700 root root -"
        ];

        systemd.services.lmproxy = {
          description = "LM / Apex secure router client";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          wants = [ "network.target" ];

          path = [
            shims
            pkgs.coreutils
            pkgs.procps
          ];

          serviceConfig = {
            Type = "simple";
            ExecStartPre = "${lib.getExe' pkgs.coreutils "install"} -d -m 700 /tmp/${runDir}";
            ExecStart = "${lmproxyPkg}/libexec/lmproxy/${svc} -apex-openwrt -d /tmp/${runDir}";

            Restart = "always";
            RestartSec = 2;

            MemoryMax = cfg.memoryMax;
            LimitCORE = 0;
            LimitNOFILE = 65535;

            # Deliberately no PrivateTmp (the control socket and runtime dir
            # live in /tmp) and no ProtectSystem (the sealed OSS address cache
            # lives under /etc).
            ProtectHome = true;
            PrivateDevices = true;
            ProtectKernelLogs = true;
            RestrictSUIDSGID = true;
            NoNewPrivileges = true;
          };
        };

        # Process alive but unresponsive means the mixed port is dead: restart
        # the daemon so the session unit can log in and start the proxy again.
        systemd.services.lmproxy-health = {
          description = "LM / Apex client health probe (restart when unresponsive)";
          after = [ "lmproxy.service" ];
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = 60;
          };
          script = ''
            set -u
            export PATH=${lib.makeBinPath [
              pkgs.coreutils
              pkgs.curl
              pkgs.jq
            ]}
            S=/tmp/${runDir}/control.sock
            [ -S "$S" ] || exit 0
            if ${lib.getExe pkgs.curl} -s --max-time 10 --unix-socket "$S" -X POST \
                 -H 'Content-Type: application/json' -d '{}' http://localhost/state \
                 | ${lib.getExe pkgs.jq} -e '.ok == true' >/dev/null 2>&1; then
              exit 0
            fi
            echo "control socket unresponsive: restarting lmproxy" >&2
            ${config.systemd.package}/bin/systemctl restart lmproxy.service
          '';
        };

        systemd.timers.lmproxy-health = {
          description = "LM / Apex client health probe timer";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "2min";
            OnUnitActiveSec = "30s";
          };
        };

        systemd.services.lmproxy-session = lib.mkIf (cfg.accountFile != null) {
          description = "LM / Apex client: ensure logged in and proxy started";
          after = [ "lmproxy.service" ];
          wants = [ "lmproxy.service" ];
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = 300;
          };
          script = ''
            set -u
            export PATH=${lib.makeBinPath [
              pkgs.coreutils
              pkgs.curl
              pkgs.jq
            ]}
            S=/tmp/${runDir}/control.sock
            C=${lib.getExe pkgs.curl}
            J=${lib.getExe pkgs.jq}
            ACCOUNT=${lib.escapeShellArg cfg.accountFile}

            post() { "$C" -sS --max-time 60 --unix-socket "$S" -X POST \
                       -H 'Content-Type: application/json' -d "$2" "http://localhost/$1"; }

            poll_pending() {
              resp="$1"
              limit="$2"
              n=0
              pending=$(printf '%s' "$resp" | "$J" -r '.pending // false' 2>/dev/null || echo false)
              while [ "$pending" = "true" ]; do
                [ "$n" -lt "$limit" ] || { echo "operation timed out waiting for job" >&2; return 1; }
                job=$(printf '%s' "$resp" | "$J" -r '.job // empty' 2>/dev/null || true)
                case "$job" in "" | *[!0-9]*) echo "operation returned no numeric job id" >&2; return 1 ;; esac
                resp=$(post state "{\"job\":$job}") || return 1
                n=$((n + 1))
                pending=$(printf '%s' "$resp" | "$J" -r '.pending // false' 2>/dev/null || echo false)
              done
              if printf '%s' "$resp" | "$J" -e '.ok == false' >/dev/null 2>&1; then
                echo "operation failed: $(printf '%s' "$resp" | "$J" -r '.message // "unknown"' 2>/dev/null || echo unknown)" >&2
                return 1
              fi
              printf '%s\n' "$resp"
            }

            i=0
            while [ ! -S "$S" ] && [ "$i" -lt 30 ]; do sleep 1; i=$((i + 1)); done
            [ -S "$S" ] || { echo "control socket not ready, retrying later" >&2; exit 0; }

            state=$(post state '{}') || { echo "cannot read state, retrying later" >&2; exit 0; }
            case "$state" in
              *'"logged_in":true'*) exit 0 ;;
            esac

            [ -r "$ACCOUNT" ] || { echo "missing $ACCOUNT, not logging in" >&2; exit 0; }

            echo "session not in memory (restarted), logging in again"
            login_resp=$("$C" -sS --max-time 165 --unix-socket "$S" -X POST \
              -H 'Content-Type: application/json' --data-binary "@$ACCOUNT" http://localhost/login) || {
              echo "login request failed" >&2; exit 1; }
            poll_pending "$login_resp" 120 >/dev/null || exit 1

            echo "login ok, starting proxy"
            start_resp=$(post start '{}') || { echo "start request failed" >&2; exit 1; }
            poll_pending "$start_resp" 150 >/dev/null || exit 1

            ${preferredAssign}
            if [ -n "$want" ]; then
              i=0
              while [ "$i" -lt 50 ]; do
                st=$(post state '{}')
                sel=$(printf '%s' "$st" | "$J" -r --arg g ${lib.escapeShellArg cfg.selectorGroup} \
                        '.state.groups[]?|select(.name==$g)|.nodes[]?|select(.selected)|.name' 2>/dev/null)
                [ -n "$sel" ] && break
                sleep 3; i=$((i + 1))
              done
              if [ "$sel" = "$want" ]; then
                echo "selector already at $want"
              else
                id=$(printf '%s' "$st" | "$J" -r --arg g ${lib.escapeShellArg cfg.selectorGroup} --arg n "$want" \
                       '.state.groups[]?|select(.name==$g)|.nodes[]?|select(.name==$n)|.id' 2>/dev/null)
                if [ -n "$id" ]; then
                  sel_resp=$(post select "$(jq -cn --arg id "$id" '{id:$id}')") || true
                  poll_pending "$sel_resp" 30 >/dev/null || echo "selector switch did not complete" >&2
                  echo "selector switched to $want"
                else
                  echo "no entry $want in ${cfg.selectorGroup}, keeping vendor default" >&2
                fi
              fi
            fi
          '';
        };

        systemd.timers.lmproxy-session = lib.mkIf (cfg.accountFile != null) {
          description = "LM / Apex client session recovery timer";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "30s";
            OnUnitActiveSec = "2min";
          };
        };

        systemd.services.lmproxy-vendor-update = lib.mkIf cfg.autoUpdate.enable {
          description = "LM / Apex client: update vendor APK lock and rebuild NixOS";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          environment = config.nix.envVars // {
            HOME = "/root";
          };
          path = [
            pkgs.coreutils
            pkgs.gitMinimal
            pkgs.curl
            config.nix.package
            config.programs.ssh.package
          ];
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = 1800;
            ExecStart = vendorUpdateScript;
          };
        };

        systemd.timers.lmproxy-vendor-update = lib.mkIf cfg.autoUpdate.enable {
          description = "LM / Apex client vendor APK update timer";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = cfg.autoUpdate.dates;
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        };
      }
    ))
  ];
}
