# NixOS module for the LM / Apex secure router client.
#
# The vendor binary is static Go and does not use procd/UCI/LuCI. Its only
# OpenWrt dependencies are hard-coded paths:
#   /etc/rc.common and /etc/init.d/<svc>  -- firewall action
#   /usr/share/<pkg>/geodata               -- pinned public geodata
#   /tmp/<pkg>/control.sock                -- root-only headless control socket
#   /etc/apex_<svc>/oss-addresses.v1       -- sealed OSS address cache
# This module provides the OpenWrt shims (rc.common, uci, fw4), installs those
# paths, runs the daemon under systemd, and keeps the vendor nftables table
# alive across NixOS nftables reloads.
#
# Three measured runtime requirements:
#   1. /tmp must be tmpfs and the runtime directory root-owned 0700.
#   2. The geodata files must be at /usr/share/<pkg>/geodata/.
#   3. No disk swap; no zram writeback; RLIMIT_CORE=0 and PR_SET_DUMPABLE=0.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.lmproxy;

  # Hard-coded constants in the vendor binary. The package name uses hyphens
  # and the service/init script name uses underscores.
  svc = "apex_ua_net_lmcl_82bf42b23026";
  pkg = "apex-ua-net-lmcl-82bf42b23026";
  runDir = pkg;

  # Firewall ownership and tproxy constants from the vendor init script.
  tproxyMark = "0xf2988a";
  tproxyTable = "15898762";
  tproxyRulePref = "19762";
in
{
  options.services.lmproxy = {
    enable = lib.mkEnableOption "the LM / Apex secure router client";

    package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Prebuilt lmproxy package (for example packages.x86_64-linux.lmproxy).
        Takes precedence over vendorPackage.
      '';
    };

    vendorPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Raw OpenWrt 25.12 .apk staged in the Nix store. It is unpacked by
        package.nix when package is null.
      '';
    };

    lanInterface = lib.mkOption {
      type = lib.types.str;
      default = "lan0";
      description = ''
        LAN device name reported to the vendor OpenWrt uci shim
        (network.lan.device). Used by transparent proxy and DNS hijack rules.
      '';
    };

    transparentProxy = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "LAN IPv4 transparent proxy (tproxy).";
    };

    dnsHijack = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Hijack LAN port 53 to the vendor DNS port.";
    };

    dnsMode = lib.mkOption {
      type = lib.types.enum [
        "fake-ip"
        "redir-host"
      ];
      default = "fake-ip";
      description = "Initial DNS mode exposed through the uci shim.";
    };

    allowLan = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Initial allow_lan value exposed through the uci shim.";
    };

    tproxyPort = lib.mkOption {
      type = lib.types.port;
      default = 53662;
      description = "Vendor transparent proxy port.";
    };

    dnsPort = lib.mkOption {
      type = lib.types.port;
      default = 53663;
      description = "Vendor DNS port.";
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

    redirPort = lib.mkOption {
      type = lib.types.port;
      default = 53661;
      description = "Vendor redirect port (kept for the uci shim).";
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
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.enable || cfg.package != null || cfg.vendorPackage != null;
          message = "services.lmproxy.enable requires services.lmproxy.package or services.lmproxy.vendorPackage.";
        }
        {
          assertion = !cfg.enable || cfg.preferredGroup == null || cfg.selectorGroup != "";
          message = "services.lmproxy.preferredGroup requires services.lmproxy.selectorGroup.";
        }
      ];
    }

    (lib.mkIf cfg.enable (
      let
        lmproxyPkg =
          if cfg.package != null then
            cfg.package
          else if cfg.vendorPackage != null then
            pkgs.callPackage ./package.nix { src = cfg.vendorPackage; }
          else
            throw "services.lmproxy.enable requires services.lmproxy.package or services.lmproxy.vendorPackage";

        firewallActive = cfg.transparentProxy || cfg.dnsHijack;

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

        # UCI shim for the vendor binary and its init script. Unknown keys fail
        # so the vendor code keeps its built-in defaults.
        uciShim = pkgs.writeShellScript "uci" ''
          if [ "$1" = "-q" ]; then shift; fi
          [ "$1" = "get" ] || exit 1
          case "$2" in
            network.lan.device) printf '%s\n' ${lib.escapeShellArg cfg.lanInterface} ;;
            ${svc}.config.transparent_proxy) printf '%s\n' "${if cfg.transparentProxy then "1" else "0"}" ;;
            ${svc}.config.dns_hijack) printf '%s\n' "${if cfg.dnsHijack then "1" else "0"}" ;;
            ${svc}.config.dns_mode) printf '%s\n' ${lib.escapeShellArg cfg.dnsMode} ;;
            ${svc}.config.allow_lan) printf '%s\n' "${if cfg.allowLan then "1" else "0"}" ;;
            ${svc}.config.tproxy_port) printf '%s\n' "${toString cfg.tproxyPort}" ;;
            ${svc}.config.dns_port) printf '%s\n' "${toString cfg.dnsPort}" ;;
            ${svc}.config.mixed_port) printf '%s\n' "${toString cfg.mixedPort}" ;;
            ${svc}.config.api_port) printf '%s\n' "${toString cfg.apiPort}" ;;
            ${svc}.config.redir_port) printf '%s\n' "${toString cfg.redirPort}" ;;
            *) exit 1 ;;
          esac
          exit 0
        '';

        # The vendor script uses `command -v fw4` as a capability probe and
        # writes nftables rules itself.
        fw4Shim = pkgs.writeShellScript "fw4" ''
          echo "lmproxy: fw4 shim invoked ($*) - rules are not written here" >&2
          exit 0
        '';

        shims = pkgs.runCommand "lmproxy-openwrt-shims" { } ''
          mkdir -p "$out/bin"
          ln -s ${uciShim} "$out/bin/uci"
          ln -s ${fw4Shim} "$out/bin/fw4"
        '';

        # Unconditional cleanup on stop/crash. If the vendor ownership marker
        # in /tmp is gone (for example after a daemon crash), the vendor's own
        # clear_firewall silently skips removal; stale tproxy rules with a dead
        # process would blackhole new LAN connections.
        netClean = pkgs.writeShellScript "lmproxy-netclean" ''
          set -eu
          ${lib.getExe' pkgs.nftables "nft"} delete table inet apex_${svc} 2>/dev/null || true
          while ${lib.getExe' pkgs.iproute2 "ip"} rule del pref ${tproxyRulePref} fwmark ${tproxyMark} table ${tproxyTable} 2>/dev/null; do :; done
          ${lib.getExe' pkgs.iproute2 "ip"} route flush table ${tproxyTable} 2>/dev/null || true
          ${lib.getExe' pkgs.coreutils "rm"} -rf /tmp/apex-transparent-owner
        '';

        # NixOS nftables reload deletes the vendor table too. Restore it after
        # nftables start/reload only when the proxy is running.
        refirewall = pkgs.writeShellScript "lmproxy-refirewall" ''
          set -eu
          S=/tmp/${runDir}/control.sock
          [ -S "$S" ] || exit 0
          state=$(${lib.getExe pkgs.curl} -s --max-time 5 --unix-socket "$S" -X POST \
            -H 'Content-Type: application/json' -d '{}' http://localhost/state) || exit 0
          case "$state" in *'"running":true'*) ;; *) exit 0 ;; esac
          export PATH=${shims}/bin:${pkgs.nftables}/bin:${pkgs.iproute2}/bin:${pkgs.coreutils}/bin:${pkgs.procps}/bin
          ${netClean}
          exec /etc/init.d/${svc} firewall
        '';
      in
      {
        boot.tmp.useTmpfs = true;

        boot.kernelModules = lib.optional cfg.transparentProxy "nft_tproxy"
        ++ lib.optional firewallActive "nft_nat";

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
          after = [
            "network.target"
            "nftables.service"
          ];
          wants = [ "network.target" ];

          path = [
            shims
            pkgs.nftables
            pkgs.iproute2
            pkgs.coreutils
            pkgs.procps
          ];

          serviceConfig = {
            Type = "simple";
            ExecStartPre = "${lib.getExe' pkgs.coreutils "install"} -d -m 700 /tmp/${runDir}";
            ExecStart = "${lmproxyPkg}/libexec/lmproxy/${svc} -apex-openwrt -d /tmp/${runDir}";

            Restart = "always";
            RestartSec = 2;

            ExecStopPost = "${netClean}";

            MemoryMax = cfg.memoryMax;
            LimitCORE = 0;
            LimitNOFILE = 65535;

            # Deliberately no PrivateTmp (the control socket and firewall
            # ownership marker live in /tmp) and no ProtectSystem (the sealed
            # OSS address cache lives under /etc).
            ProtectHome = true;
            PrivateDevices = true;
            ProtectKernelLogs = true;
            RestrictSUIDSGID = true;
            NoNewPrivileges = true;
          };
        };

        systemd.services.nftables = lib.mkIf firewallActive {
          postStart = "${refirewall}";
          serviceConfig.ExecReload = lib.mkAfter [ "${refirewall}" ];
        };

        # Process alive but unresponsive is the worst state: tproxy rules stay
        # while nothing listens. Fail open (remove rules), then restart.
        systemd.services.lmproxy-health = {
          description = "LM / Apex client health probe (fail open and restart)";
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
            echo "control socket unresponsive: failing open, then restarting lmproxy" >&2
            ${netClean}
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
      }
    ))
  ];
}
