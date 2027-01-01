# Smart queue management on a WAN link: HTB shapes just below the line rate,
# fq_pie under it does per-flow queueing with PIE AQM. Egress is shaped on the
# interface itself, ingress on an IFB that the interface's ingress hook
# redirects everything to. Shaping below the bottleneck moves the queue here,
# where fq_pie keeps it short and fair, out of the CPE/ISP buffers.
#
# With `bulk`, egress gets a second, low-priority class (1:20) beside the
# normal one (1:10): traffic whose skb priority is set to it (nftables `meta
# priority`) only gets what the normal class leaves over,
# plus `bulk.minMbit`. Needed for traffic fq_pie cannot be fair to on its own:
# a flood of one-packet flows (each to its own address, say) is thousands of flows to fq_pie, and each gets as much as a real connection.
{
  lib,
  pkgs,
  utils,
  config,
  ...
}:

let
  cfg = config.lh.router.sqm;
  inherit (cfg) interface;
  # IFNAMSIZ: 15 characters max.
  ifb = builtins.substring 0 15 "ifb-${interface}";
  device = "sys-subsystem-net-devices-${utils.escapeSystemdPath interface}.device";

  # ~1 ms worth of bytes at the shaped rate, never below ten full frames.
  # HTB's computed default is far too small at hundreds of Mbit/s and makes
  # the shaper undershoot.
  burstBytes = mbit: lib.max (mbit * 125) (10 * 1514);

  # Shape `dev` at `mbit` with HTB and hang fq_pie under its single class.
  shape = dev: mbit: ''
    tc qdisc replace dev ${dev} root handle 1: stab ${cfg.overhead} htb default 10
    tc class replace dev ${dev} parent 1: classid 1:10 htb \
      rate ${toString mbit}Mbit ceil ${toString mbit}Mbit \
      burst ${toString (burstBytes mbit)} cburst ${toString (burstBytes mbit)}
    tc qdisc replace dev ${dev} parent 1:10 handle 10: fq_pie ${cfg.fqPieArgs}
  '';

  # The same with a bulk class: 1:1 holds the whole rate, 1:10 (prio 0) is
  # guaranteed all of it but `bulk.minMbit` and is served first, 1:20 (prio 7)
  # gets the rest. Both may borrow up to the full rate. Rebuilt from scratch,
  # since `replace` cannot move 1:10 under a new parent.
  shapeBulk = dev: mbit: ''
    tc qdisc del dev ${dev} root 2>/dev/null || true
    tc qdisc add dev ${dev} root handle 1: stab ${cfg.overhead} htb default 10
    tc class add dev ${dev} parent 1: classid 1:1 htb \
      rate ${toString mbit}Mbit ceil ${toString mbit}Mbit \
      burst ${toString (burstBytes mbit)} cburst ${toString (burstBytes mbit)}
    tc class add dev ${dev} parent 1:1 classid 1:10 htb prio 0 \
      rate ${toString (mbit - cfg.bulk.minMbit)}Mbit ceil ${toString mbit}Mbit \
      burst ${toString (burstBytes mbit)} cburst ${toString (burstBytes mbit)}
    tc class add dev ${dev} parent 1:1 classid 1:20 htb prio 7 \
      rate ${toString cfg.bulk.minMbit}Mbit ceil ${toString mbit}Mbit \
      burst ${toString (burstBytes mbit)} cburst ${toString (burstBytes mbit)}
    tc qdisc add dev ${dev} parent 1:10 handle 10: fq_pie ${cfg.fqPieArgs}
    tc qdisc add dev ${dev} parent 1:20 handle 20: fq_pie ${cfg.fqPieArgs}
  '';
in
{
  options.lh.router.sqm = {
    enable = lib.mkEnableOption "HTB + fq_pie shaping (egress + IFB ingress) on a WAN interface";
    interface = lib.mkOption {
      type = lib.types.str;
      example = "uplink";
      description = "The WAN interface to shape.";
    };
    downloadMbit = lib.mkOption {
      type = lib.types.ints.positive;
      description = ''
        Ingress shaping rate, ~90 % of the measured download rate. It must stay
        below the real bottleneck, or the ISP's buffer fills first and the
        bufferbloat comes back.
      '';
    };
    uploadMbit = lib.mkOption {
      type = lib.types.ints.positive;
      description = "Egress shaping rate, ~90 % of the measured upload rate.";
    };
    overhead = lib.mkOption {
      type = lib.types.str;
      default = "overhead 44 mpu 84 linklayer ethernet";
      description = ''
        `tc stab` link-layer arguments, so HTB counts what the wire carries,
        not just the IP packet. The default over-estimates for
        ethernet/DOCSIS/GPON, which costs a little throughput but never lets a
        stream of small packets slip past the shaper.
      '';
    };
    bulk = {
      enable = lib.mkEnableOption "a low-priority egress class (1:20) for traffic marked with `bulk.priority`";
      minMbit = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1;
        description = "Upload the bulk class keeps even when the normal class wants it all.";
      };
      priority = lib.mkOption {
        type = lib.types.int;
        readOnly = true;
        default = 65568; # 0x00010020, classid 1:20
        description = ''
          skb priority that puts a packet in the bulk class (HTB takes a
          priority equal to one of its class ids as that class). Set it with
          nftables `meta priority` after routing (postrouting or output).
        '';
      };
    };
    fqPieArgs = lib.mkOption {
      type = lib.types.str;
      default = "ecn";
      description = "Arguments for the fq_pie leaf qdisc (both directions).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.bulk.enable || cfg.bulk.minMbit < cfg.uploadMbit;
        message = "lh.router.sqm.bulk.minMbit must stay below uploadMbit.";
      }
    ];
    boot.kernelModules = [
      "ifb"
      "sch_htb"
      "sch_fq_pie"
      "act_mirred"
      "cls_matchall"
    ];
    # The ifb module otherwise creates ifb0/ifb1 on load; the unit makes its own.
    boot.extraModprobeConfig = "options ifb numifbs=0";

    systemd.services."sqm-${interface}" = {
      description = "HTB + fq_pie shaping on ${interface}";
      bindsTo = [ device ];
      after = [
        device
        "systemd-networkd.service"
      ];
      wantedBy = [
        "multi-user.target"
        device
      ];
      path = [ pkgs.iproute2 ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      # A changed rate re-runs the script on switch (`replace` is idempotent).
      restartTriggers = [
        cfg.downloadMbit
        cfg.uploadMbit
        cfg.overhead
        cfg.fqPieArgs
        cfg.bulk.enable
        cfg.bulk.minMbit
      ];
      script = ''
        set -eu
        # Egress
        ${(if cfg.bulk.enable then shapeBulk else shape) interface cfg.uploadMbit}

        # Ingress: redirect everything arriving on the WAN to the IFB and shape
        # it there on its way out of the IFB.
        ip link show ${ifb} >/dev/null 2>&1 || ip link add name ${ifb} type ifb
        ip link set ${ifb} up
        ${shape ifb cfg.downloadMbit}
        tc qdisc del dev ${interface} ingress 2>/dev/null || true
        tc qdisc add dev ${interface} handle ffff: ingress
        tc filter add dev ${interface} parent ffff: matchall \
          action mirred egress redirect dev ${ifb}
      '';
      preStop = ''
        tc qdisc del dev ${interface} ingress 2>/dev/null || true
        tc qdisc del dev ${interface} root 2>/dev/null || true
        ip link del ${ifb} 2>/dev/null || true
      '';
    };
  };
}
