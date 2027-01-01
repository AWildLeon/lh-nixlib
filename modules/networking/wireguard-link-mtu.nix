# Mirror every WireGuard netdev's MTU into the [Link] section of its .network.
#
# networkd applies `[NetDev] MTUBytes` only when it creates the interface. A
# tunnel that already exists keeps its old MTU across a switch, so a lowered
# MTU silently never reaches the kernel until the next reboot, while anything
# derived from the declared value (an MSS clamp) already assumes it has.
# `[Link] MTUBytes` in the matching .network is re-applied whenever networkd
# reconfigures the link (on the reload a switch triggers), so the change lands
# live.
#
# The netdev stays the single place an MTU is declared (lib.wireguard.mkTunnel
# `mtu`, networking.wireguard.interfaces.<name>.mtu, or a hand-written
# MTUBytes); this module derives the link value from it.
{ config, lib, ... }:
let
  cfg = config.lh.networking.wireguardLinkMtu;

  # interface name -> MTU, for WireGuard netdevs that declare one.
  netdevMtus = lib.listToAttrs (
    lib.concatLists (
      lib.mapAttrsToList (
        attr: netdev:
        lib.optional ((netdev.netdevConfig.Kind or null) == "wireguard" && netdev.netdevConfig ? MTUBytes) (
          lib.nameValuePair (netdev.netdevConfig.Name or attr) netdev.netdevConfig.MTUBytes
        )
      ) config.systemd.network.netdevs
    )
  );

  outer = config;
in
{
  options.lh.networking.wireguardLinkMtu.enable = lib.mkEnableOption ''
    copying each WireGuard netdev's MTU into the `[Link]` section of its
    `.network`, so that a changed MTU reaches a running tunnel without a reboot'';

  options.systemd.network.networks = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { config, ... }:
        let
          name = config.matchConfig.Name or null;
        in
        {
          config.linkConfig = lib.mkIf (cfg.enable && builtins.isString name && netdevMtus ? ${name}) {
            MTUBytes = lib.mkDefault (toString netdevMtus.${name});
          };
        }
      )
    );
  };

  # A hand-set [Link] MTUBytes that disagrees with the netdev would run the
  # link at one MTU while everything derived from the netdev assumes the other.
  config.assertions = lib.mkIf cfg.enable (
    lib.mapAttrsToList (
      attr: network:
      let
        name = network.matchConfig.Name or null;
        linkMtu = network.linkConfig.MTUBytes or null;
      in
      {
        assertion =
          !(builtins.isString name && netdevMtus ? ${name} && linkMtu != null)
          || toString linkMtu == toString netdevMtus.${name};
        message = "systemd.network.networks.${attr}: linkConfig.MTUBytes (${toString linkMtu}) disagrees with the WireGuard netdev ${toString name} (${
          toString (netdevMtus.${name} or "")
        }). Declare the MTU once, on the netdev.";
      }
    ) outer.systemd.network.networks
  );
}
