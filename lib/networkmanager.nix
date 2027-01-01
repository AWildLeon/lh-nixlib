{ lib }:
{
  mkWifiProfile =
    {
      profile,
      ssid,
      priority,
      secretFile,
      uuid,
      keyMgmt ? "wpa-psk",
      pmf ? 2,
    }:
    {
      profiles.${profile} = {
        connection = {
          id = ssid;
          type = "wifi";
          autoconnect = true;
          autoconnect-priority = priority;
          inherit uuid;
        };

        wifi = {
          mode = "infrastructure";
          inherit ssid;
        };

        wifi-security = {
          key-mgmt = keyMgmt;
          inherit pmf;
          psk-flags = 1;
        };

        ipv4.method = "auto";
        ipv6 = {
          addr-gen-mode = "stable-privacy";
          method = "auto";
        };
      };

      secrets.entries = [
        {
          matchId = ssid;
          matchType = "wifi";
          matchSetting = "802-11-wireless-security";
          key = "psk";
          file = secretFile;
        }
      ];
    };

  mkEthernetProfile =
    {
      profile,
      name,
      uuid,
      interface,
      macAddress,
      address,
      gateway,
      dns,
      ipv6Address,
      ipv6Gateway,
      autoconnect ? false,
      priority ? 0,
    }:
    {
      ${profile} = {
        connection = {
          id = name;
          type = "ethernet";
          interface-name = interface;
          autoconnect-priority = priority;
          inherit autoconnect uuid;
        };

        ethernet.mac-address = macAddress;

        ipv4 = {
          method = "manual";
          addresses = address;
          inherit gateway dns;
        };

        ipv6 = {
          method = "manual";
          addresses = ipv6Address;
          gateway = ipv6Gateway;
          addr-gen-mode = "stable-privacy";
          ip6-privacy = 2;
          ignore-auto-routes = true;
        };
      };
    };

  mkVlanProfile =
    {
      profile,
      name,
      uuid,
      parent,
      vlanId,
      ipv4Address,
      ipv6Address,
    }:
    {
      ${profile} = {
        connection = {
          id = name;
          type = "vlan";
          interface-name = "${parent}.${toString vlanId}";
          autoconnect = true;
          inherit uuid;
        };

        vlan = {
          id = vlanId;
          inherit parent;
        };

        ipv4 = {
          method = "manual";
          addresses = ipv4Address;
          never-default = true;
        };

        ipv6 = {
          method = "manual";
          addresses = ipv6Address;
          never-default = true;
        };
      };
    };

  mkWakeOnLanProfile =
    {
      profile,
      name,
      uuid,
      interface,
      macAddress,
      wakeOnLan ? 64,
    }:
    {
      ${profile} = {
        connection = {
          id = name;
          type = "ethernet";
          interface-name = interface;
          autoconnect = true;
          inherit uuid;
        };

        ethernet = {
          mac-address = macAddress;
          wake-on-lan = wakeOnLan;
        };

        ipv4.method = "disabled";
        ipv6.method = "disabled";
      };
    };

  mkSecretEnvironmentScript =
    {
      pkgs,
      secrets,
      secretPrefix,
      outputFile,
    }:
    let
      matchingSecrets = lib.filterAttrs (name: _: lib.hasPrefix secretPrefix name) secrets;
      environmentName = name: lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] name);
      writeSecret = name: secret: ''
        printf '%s=' '${environmentName name}' >> "$tempFile"
        ${pkgs.coreutils}/bin/tr -d '\n' < ${lib.escapeShellArg secret.path} >> "$tempFile"
        printf '\n' >> "$tempFile"
      '';
    in
    ''
      tempFile="$(${pkgs.coreutils}/bin/mktemp ${lib.escapeShellArg "${outputFile}.XXXXXX"})"
      trap 'if [[ -n "$tempFile" ]]; then ${pkgs.coreutils}/bin/rm -f -- "$tempFile"; fi' EXIT

      ${lib.concatMapStringsSep "\n" (name: writeSecret name matchingSecrets.${name}) (
        lib.attrNames matchingSecrets
      )}

      ${pkgs.coreutils}/bin/chown root:root "$tempFile"
      ${pkgs.coreutils}/bin/chmod 0600 "$tempFile"
      ${pkgs.coreutils}/bin/mv -T "$tempFile" ${lib.escapeShellArg outputFile}
      tempFile=""
    '';
}
