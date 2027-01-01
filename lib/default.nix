{ lib }:
{
  modules = import ./modules { inherit lib; };
  networkmanager = import ./networkmanager.nix { inherit lib; };
  # A function: `lh.lib.python { inherit pkgs; }`.
  python = import ./python.nix;
  wireguard = import ./wireguard.nix;
}
