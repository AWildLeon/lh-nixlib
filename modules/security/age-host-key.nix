{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.lh.security.ageHostKey;
  imp = config.lh.system.impermanence;

  dir = "/etc/age";
  key = "${dir}/host_pq_key";
in
{
  options.lh.security.ageHostKey = {
    enable = lib.mkEnableOption ''
      a per-host post-quantum age identity (ML-KEM-768 + X25519, `age1pq1…`)
      at `/etc/age/host_pq_key` (recipient in `host_pq_key.pub`), generated on
      the host's first boot. The SSH host keys can't serve here: ML-DSA only
      signs, and the Ed25519 key converts to a classical X25519 recipient
      only'';

    identityPath = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      # impermanence bind-mounts /etc/age only in stage 2 (local-fs.target);
      # agenix decrypts earlier, in the activation, so it reads the backing
      # file on the neededForBoot persistent volume.
      default = if imp.enable then "${imp.persistentPath}${key}" else key;
      defaultText = lib.literalMD "`/etc/age/host_pq_key`, its backing file under the persistent path on impermanent hosts";
      description = "Where agenix reads the identity (`age.identityPaths`).";
    };
  };

  config = lib.mkIf cfg.enable {
    lh.system.impermanence.persistentDirectories = lib.mkIf imp.enable [
      {
        directory = dir;
        mode = "0755";
      }
    ];

    # A systemd unit, not an activation script: nixos-install runs the
    # activation script in the chroot (nixos-enter), so a key generated there
    # would be baked into a Proxmox template and shared by every clone. Units
    # first run when the installed system boots — the same reason the sshd host
    # keys are unique per clone.
    systemd.services.lh-age-host-key = {
      description = "Generate the post-quantum age host identity";
      wantedBy = [ "multi-user.target" ];
      unitConfig = {
        ConditionPathExists = "!${key}";
        # The impermanence bind mount, so the key lands on the persistent volume.
        RequiresMountsFor = dir;
      };
      path = [
        pkgs.age
        pkgs.coreutils
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        UMask = "0077";
      };
      script = ''
        key=${lib.escapeShellArg key}
        mkdir -p ${dir}
        chmod 0755 ${dir}
        rm -f "$key.tmp" "$key.pub.tmp"
        age-keygen -pq -o "$key.tmp"
        age-keygen -y "$key.tmp" > "$key.pub.tmp"
        chmod 0644 "$key.pub.tmp"
        mv -f "$key.pub.tmp" "$key.pub"
        # The private key lands last: its presence is the "done" marker.
        mv -f "$key.tmp" "$key"
      '';
    };
  };
}
