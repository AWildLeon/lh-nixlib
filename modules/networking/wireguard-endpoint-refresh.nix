{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.lh.networking.wireguardEndpointRefresh;

  # networkd resolves a WireGuard hostname only while applying the .netdev.
  # Keep the original Endpoint string from the evaluated networkd config so it
  # can be handed back to wg(8) after the DNS record changes.
  isLiteralEndpoint =
    endpoint:
    builtins.match "[0-9]{1,3}(\\.[0-9]{1,3}){3}:[0-9]+" endpoint != null
    # networkd requires brackets around literal IPv6 endpoints. DNS names are
    # never bracketed, so no second address parser is needed here.
    || lib.hasPrefix "[" endpoint;

  dynamicPeers = lib.concatLists (
    lib.mapAttrsToList
      (
        netdevName: netdev:
        let
          interface = netdev.netdevConfig.Name or netdevName;
        in
        map
          (peer: {
            inherit interface;
            endpoint = peer.Endpoint;
            publicKey = peer.PublicKey;
          })
          (
            builtins.filter (
              peer: peer ? Endpoint && peer ? PublicKey && !isLiteralEndpoint peer.Endpoint
            ) netdev.wireguardPeers
          )
      )
      (
        lib.filterAttrs (
          _: netdev: netdev.enable && (netdev.netdevConfig.Kind or null) == "wireguard"
        ) config.systemd.network.netdevs
      )
  );

  refreshScript = pkgs.writeShellScript "wireguard-endpoint-refresh" (
    ''
      failed=0
    ''
    + lib.concatMapStringsSep "\n" (
      peer:
      let
        interface = lib.escapeShellArg peer.interface;
        endpoint = lib.escapeShellArg peer.endpoint;
        failureMessage = lib.escapeShellArg "Failed to refresh WireGuard endpoint ${peer.endpoint} on ${peer.interface}";
        publicKey = lib.escapeShellArg peer.publicKey;
      in
      ''
        if ! ${pkgs.wireguard-tools}/bin/wg set ${interface} peer ${publicKey} endpoint ${endpoint}; then
          printf '%s\n' ${failureMessage} >&2
          failed=1
        fi
      ''
    ) dynamicPeers
    + ''
      exit "$failed"
    ''
  );
in
{
  options.lh.networking.wireguardEndpointRefresh = {
    enable = lib.mkEnableOption "periodic DNS re-resolution for systemd-networkd WireGuard peers";

    interval = lib.mkOption {
      type = lib.types.str;
      default = "5m";
      description = "How often hostname-based WireGuard endpoints are resolved again.";
    };

    randomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "30s";
      description = "Maximum random delay added to each endpoint refresh run.";
    };
  };

  config = lib.mkIf (cfg.enable && dynamicPeers != [ ]) {
    systemd.services.wireguard-endpoint-refresh = {
      description = "Re-resolve dynamic WireGuard peer endpoints";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = refreshScript;
        CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
          "AF_UNIX"
        ];
      };
    };

    systemd.timers.wireguard-endpoint-refresh = {
      description = "Periodically re-resolve dynamic WireGuard peer endpoints";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1m";
        OnUnitActiveSec = cfg.interval;
        RandomizedDelaySec = cfg.randomizedDelaySec;
        Unit = "wireguard-endpoint-refresh.service";
      };
    };
  };
}
