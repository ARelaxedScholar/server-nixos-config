{
  imports = [ ./disko-os.nix ];

  disko.devices = {
    # DANGER: `disko` on *this* file formats every disk it declares, including
    # this 4TB drive. That drive holds /mnt/data and, under
    # datapool/backups/persist_mirror, the only surviving copy of /persist
    # (secrets, postgres, /home/user, ~/.hermes).
    #
    # When reinstalling the OS drive, run disko against ./disko-os.nix
    # instead. See docs/ssd-swap-runbook.md.
    disk.data_drive = {
      type = "disk";
      device = "/dev/disk/by-id/ata-ST4000VN006-3CW104_ZW6365MF";
      content = {
        type = "gpt";
        partitions = {
          luks_data = {
            size = "100%";
            content = {
              type = "luks";
              name = "crypted_data";
              settings = {
                keyFile = "/persist/etc/secrets/data_drive.key";
                allowDiscards = false;
              };
              content = {
                type = "zfs";
                pool = "datapool";
              };
            };
          };
        };
      };
    };

    zpool.datapool = {
      type = "zpool";
      rootFsOptions = {
        acltype = "posixacl";
        atime = "off";
        compression = "zstd";
        mountpoint = "none";
        xattr = "sa";
      };
      options.ashift = "12";
      datasets = {
        "storage" = {
          type = "zfs_fs";
          mountpoint = "/mnt/data";
          mountOptions = [ "nofail" ];
        };
      };
    };
  };
}
