# Drop page cache nobody reads any more, so a VM's host gets the memory back.
#
# Free page reporting (on by default in Proxmox' balloon device) returns only
# memory the guest has freed, and Linux keeps page cache until it runs short.
# DAMON watches which memory is accessed and evicts the cold part.
#
# A unit, not boot.kernelParams: it takes effect on a deploy, without a reboot.
{ config, lib, ... }:
let
  cfg = config.lh.system.memoryReclaim;
in
{
  options.lh.system.memoryReclaim = {
    enable = lib.mkEnableOption "proactive eviction of cold page cache (DAMON_RECLAIM), which returns it to the hypervisor";

    coldAfterSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = "How long memory must go unread before it is evicted.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.memory-reclaim = {
      description = "Evict cold page cache (DAMON_RECLAIM)";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      # The parameters are read when it is enabled. The watermarks (per mille of
      # free memory) make it run always instead of only when memory is short.
      # skip_anon: programs' own memory stays, it could only go to swap.
      script = ''
        cd /sys/module/damon_reclaim/parameters
        echo ${toString (cfg.coldAfterSeconds * 1000000)} > min_age
        echo 1000 > wmarks_high
        echo 999 > wmarks_mid
        echo 0 > wmarks_low
        echo Y > skip_anon
        echo Y > enabled
      '';
      preStop = "echo N > /sys/module/damon_reclaim/parameters/enabled";
    };
  };
}
