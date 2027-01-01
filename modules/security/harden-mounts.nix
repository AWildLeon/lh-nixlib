# lh.security.hardenMounts: nosuid, nodev and noexec on the
# writable filesystems. Programs live in /nix, setuid wrappers in
# /run/wrappers (a tmpfs of its own), so nothing legitimate is lost with the
# first two. noexec also stops a script run by its path, a git hook say, and
# loading a .so; `bash script` and memfd still work. It is a hurdle for dropped
# binaries, not a boundary.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.lh.security.hardenMounts;
  paths = [
    "/"
    "/home"
    "/root"
    "/persistent"
  ];
  noexec = path: !lib.elem path cfg.execPaths;
  flags =
    path:
    [
      "nosuid"
      "nodev"
    ]
    ++ lib.optional (noexec path) "noexec";
  # Those that are not one of the mounts above and need an exception from it.
  inner = lib.subtractLists paths cfg.execPaths;
in
{
  options = {
    # In the submodule, so only filesystems the host already has get the flags.
    fileSystems = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            config = lib.mkIf (cfg.enable && lib.elem name paths) { options = flags name; };
          }
        )
      );
    };

    lh.security.hardenMounts = {
      enable = lib.mkEnableOption ''
        nosuid, nodev and noexec on /, /home, /root and /persistent, and noexec
        on /dev/shm. Bind mounts out of /persistent inherit it'';

      execPaths = lib.mkOption {
        type = lib.types.listOf lib.types.path;
        default = [ ];
        example = [ "/var/lib/gitea" ];
        description = ''
          Directories that stay executable: one of the mounts above, or any
          directory below them (created if missing). Give the reason next to it.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !noexec "/" || config.fileSystems ? "/nix" || config.fileSystems ? "/nix/store";
        message = "lh.security.hardenMounts: /nix is not a filesystem of its own, so with noexec on / the host could not boot. Add \"/\" to execPaths.";
      }
    ];

    boot.specialFileSystems."/dev/shm".options = [ "noexec" ];

    # Not a mount option of the path: most are impermanence's bind mounts, and
    # a bind mount takes its flags from /persistent.
    systemd.services = lib.listToAttrs (
      map (
        path:
        lib.nameValuePair "lh-exec-path-${utils.escapeSystemdPath path}" {
          description = "Keep ${path} executable";
          wantedBy = [ "local-fs.target" ];
          before = [
            "local-fs.target"
            "shutdown.target"
          ];
          conflicts = [ "shutdown.target" ];
          unitConfig = {
            DefaultDependencies = false;
            RequiresMountsFor = path;
          };
          path = [
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.util-linux
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            path=${lib.escapeShellArg path}
            mkdir -p "$path"
            if ! mountpoint -q "$path"; then
              # On a live switch something (Docker) may have mounts in there,
              # which a bind mount would cover.
              if grep -qF " $path/" /proc/self/mountinfo; then
                echo "$path has mounts below it, takes effect after a reboot"
                exit 0
              fi
              mount --bind "$path" "$path"
            fi
            mount -o remount,bind,exec,nosuid,nodev "$path"
          '';
        }
      ) inner
    );
  };
}
