# Generator for a single systemd-networkd WireGuard interface.
#
# Spelled out, a tunnel is ~35 lines of identical systemd.network scaffolding
# (netdevs/networks, Kind, matchConfig, the AllowedIPs pair) wrapped around a
# handful of values that actually differ. This collapses it to those values.
#
# Exposed as `lh.lib.wireguard.mkTunnel`, so a host's tunnel file reads:
#
#   { lh, config, ... }:
#   lh.lib.wireguard.mkTunnel {
#     inherit config;
#     name = "wg20";
#     mtu = 1432;
#     peerPublicKey = "…";           # the *other* end's public key
#     presharedKeyFile = config.age.secrets.wg20_psk.path;
#     listenPort = 10000;            # listener side
#     address = [ "192.0.2.2/30" "2001:db8::1/127" ];
#   }
#
# The result is a module fragment, so a file holding several tunnels imports
# them: `imports = map lh.lib.wireguard.mkTunnel [ { … } { … } ];`
# `lh` has to be a specialArg for that (`specialArgs.lh.lib = lh-nixlib.lib`):
# as a plain module argument, using it in `imports` is infinite recursion.
#
# One peer is the common case and takes the flat peer arguments above
# (peerPublicKey, presharedKeyFile, endpoint, keepalive, routeTable,
# allowedIPs). A listener with several peers passes `peers` instead, a list of
# { publicKey; allowedIPs ? …; presharedKeyFile ? …; endpoint ? …;
#   keepalive ? …; routeTable ? …; } — the two forms are exclusive.
#
# `address = null` emits the netdev only, for hosts that declare the .network
# entry elsewhere.
#
# Optional arguments are omitted from the output entirely when unset rather
# than emitted as null, so the generated config is byte-identical to the
# hand-written form it replaces.
#
# The private key defaults to the agenix secret named `<name>_private_key`.
# Going through config.age.secrets makes a missing declaration an evaluation
# error rather than a netdev pointing at a file that never appears. Pass
# privateKeyFile explicitly for another name, or without agenix.
{
  # Every `*_wg.nix` in `dir`, as a list for `imports` (`lh` must be a
  # specialArg, see above):
  #   imports = lh.lib.wireguard.importDir ./network/wireguard;
  importDir =
    dir:
    let
      names = builtins.attrNames (builtins.readDir dir);
      isTunnel = n: builtins.match ".*_wg\\.nix" n != null;
    in
    map (n: dir + "/${n}") (builtins.filter isTunnel names);

  mkTunnel =
    {
      config,
      name,
      address ? null,
      privateKeyFile ? config.age.secrets."${name}_private_key".path,
      mtu ? null,
      # Listener side: the port this end accepts on.
      listenPort ? null,
      firewallMark ? null,
      # Single-peer form.
      peerPublicKey ? null,
      presharedKeyFile ? null,
      # Dialer side: where to reach the far end, and how to keep the NAT
      # binding alive. `endpoint` is a full "host:port" (v6 hosts bracketed).
      endpoint ? null,
      keepalive ? null,
      # "off" keeps networkd from installing routes for AllowedIPs.
      routeTable ? null,
      allowedIPs ? [
        "0.0.0.0/0"
        "::/0"
      ],
      # Multi-peer form: a list of peer attrsets (see header).
      peers ? null,
      # Anything extra for this interface's `networks.<name>` entry
      # (routing policy rules, per-link settings, …).
      extraNetworkConfig ? { },
    }:
    let
      optional = cond: attrs: if cond then attrs else { };

      mkPeer =
        {
          publicKey,
          allowedIPs ? [
            "0.0.0.0/0"
            "::/0"
          ],
          presharedKeyFile ? null,
          endpoint ? null,
          keepalive ? null,
          routeTable ? null,
        }:
        {
          PublicKey = publicKey;
          AllowedIPs = allowedIPs;
        }
        // optional (presharedKeyFile != null) { PresharedKeyFile = presharedKeyFile; }
        // optional (endpoint != null) { Endpoint = endpoint; }
        // optional (keepalive != null) { PersistentKeepalive = keepalive; }
        // optional (routeTable != null) { RouteTable = routeTable; };

      peerList =
        if peers != null then
          assert peerPublicKey == null && presharedKeyFile == null && endpoint == null && keepalive == null;
          assert routeTable == null;
          peers
        else
          assert peerPublicKey != null;
          [
            {
              publicKey = peerPublicKey;
              inherit
                allowedIPs
                presharedKeyFile
                endpoint
                keepalive
                routeTable
                ;
            }
          ];
    in
    assert address == null -> extraNetworkConfig == { };
    {
      systemd.network = {
        netdevs.${name} = {
          netdevConfig = {
            Kind = "wireguard";
            Name = name;
          }
          // optional (mtu != null) { MTUBytes = mtu; };

          wireguardPeers = map mkPeer peerList;

          wireguardConfig = {
            PrivateKeyFile = privateKeyFile;
          }
          // optional (listenPort != null) { ListenPort = listenPort; }
          // optional (firewallMark != null) { FirewallMark = firewallMark; };
        };
      }
      // optional (address != null) {
        networks.${name} = {
          matchConfig.Name = name;
          inherit address;
        }
        // extraNetworkConfig;
      };
    };
}
