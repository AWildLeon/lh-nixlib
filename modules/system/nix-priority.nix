{ config, lib, ... }:
# Nix always yields to everything else on the machine.
#
# The daemon — and every build process it spawns, since both the scheduling
# policy and `oom_score_adj` are inherited across fork — runs at idle CPU/IO
# priority and is the kernel's preferred OOM victim. A build is cheap to lose
# and trivial to restart, so it should die well before anything else does.
#
# Caveat from upstream: idle scheduling can slow or starve a `nixos-rebuild` on
# a host that is already under sustained load, since the rebuild inherits the
# same idle priority.
#
# This covers *builds*, which are children of nix-daemon. A `nix eval` or
# `nix build` invoked from a shell evaluates in the client process — a child
# of that shell, not of the daemon — so it keeps normal priority.
#
# mkDefault throughout, so a host that needs different behaviour can set the
# underlying NixOS options directly without fighting a definition conflict.
{
  options.lh.system.nixPriority.enable =
    lib.mkEnableOption "idle CPU and IO priority for the nix daemon and its builds, and making them the preferred OOM victim";

  config = lib.mkIf config.lh.system.nixPriority.enable {
    nix.daemonCPUSchedPolicy = lib.mkDefault "idle";
    nix.daemonIOSchedClass = lib.mkDefault "idle";

    systemd.services.nix-daemon.serviceConfig.OOMScoreAdjust = lib.mkDefault 1000;
  };
}
