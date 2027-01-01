{
  imports = [
    ./age-host-key.nix
    ./fail2ban.nix
    ./harden-mounts.nix
    ./hardening/misc.nix
    ./hardening/proc.nix
    ./hardening/openssh.nix
  ];
}
