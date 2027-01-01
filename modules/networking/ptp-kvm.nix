# Guest clock from the KVM host's PTP hardware clock (ptp_kvm), via chrony.
#
# The hypervisor's clock is already disciplined, so the guest reads it directly
# and needs no NTP at all: the PHC is the only source. systemd-timesyncd cannot
# use a PHC refclock, so this swaps it for chrony (the NixOS chrony module
# switches timesyncd off) and empties chrony's server list, which would
# otherwise default to `networking.timeServers`. With no servers, the
# deprecated `initstepslew` is skipped by the chrony module itself.
#
# Do not enable it on a VM whose own NTP service feeds the hypervisor: that
# closes a time loop.
{
  lib,
  config,
  ...
}:
let
  cfg = config.lh.networking.ptpKvm;
in
{
  options.lh.networking.ptpKvm = {
    enable = lib.mkEnableOption "the KVM host's PTP clock (ptp_kvm) as a chrony reference clock";
  };

  config = lib.mkIf cfg.enable {
    boot.kernelModules = [ "ptp_kvm" ];

    # Stable name for the refclock; the /dev/ptpN number depends on probe order.
    services.udev.extraRules = ''
      SUBSYSTEM=="ptp", ATTR{clock_name}=="KVM virtual PTP", SYMLINK+="ptp_kvm", TAG+="systemd"
    '';

    services.chrony = {
      enable = true;
      # The PHC is the only source, so nothing can outvote it: `trust`.
      servers = lib.mkForce [ ];
      initstepslew.enabled = lib.mkForce false;
      # Step straight away after boot (or a VM pause/migration), then slew.
      makestep = {
        enable = true;
        threshold = 1;
        limit = 3;
      };
      extraConfig = ''
        refclock PHC /dev/ptp_kvm poll 2 dpoll -2 offset 0 refid KVM trust prefer
      '';
    };

    systemd.services.chronyd = {
      wants = [ "dev-ptp_kvm.device" ];
      after = [ "dev-ptp_kvm.device" ];
    };
  };
}
