{ config, lib, ... }:
let
  cfg = config.lh.system.journald;
in
{
  options.lh.system.journald.maxRetention = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "45day";
    description = ''
      journald's MaxRetentionSec: entries older than this are deleted. Size
      caps still apply on top. null leaves journald's own default, no time limit.
    '';
  };

  config.services.journald.settings.Journal.MaxRetentionSec = lib.mkIf (
    cfg.maxRetention != null
  ) cfg.maxRetention;
}
