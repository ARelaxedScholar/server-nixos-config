{
  # OS disk only: boot SSD + `zroot` pool.
  #
  # This file is self-contained and safe to run standalone against a single
  # disk, e.g. from a NixOS installer:
  #
  #   sudo nix --experimental-features "nix-command flakes" run \
  #     github:nix-community/disko/latest -- \
  #     --mode destroy,format,mount ./hosts/swagwatch-engine/disko-os.nix
  #
  # It deliberately does NOT include the 4TB data drive: running `disko`
  # against `disko.nix` (which imports both) would also wipe /mnt/data and
  # datapool/backups/persist_mirror, the only copy of /persist.
  disko.devices = {
    disk.os_drive = {
      type = "disk";
      # Replacement boot SSD: Samsung PM883 480GB (2.5" SATA), serial
      # S45PNC1RC62082. Verify with:
      #
      #   ls -l /dev/disk/by-id/ | grep S45PNC1RC62082
      #
      # This path is only used when disko creates the pool; booting uses the
      # GPT partition labels (`ESP`, `swap`, `os_crypt`).
      device = "/dev/disk/by-id/ata-SAMSUNG_MZ7LH480HAHQ-00005_S45PNC1RC62082";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "1G";
            type = "EF00";
            # Stable name, so /boot does not depend on the drive model/serial.
            label = "ESP";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          # Disk swap, not a zvol: swap on ZFS deadlocks under memory
          # pressure. zram stays the primary swap; this is overflow.
          swap = {
            size = "16G";
            type = "8200";
            label = "swap";
            content = {
              type = "swap";
            };
          };
          luks_os = {
            size = "100%";
            label = "os_crypt";
            content = {
              type = "luks";
              name = "crypted_os";
              content = {
                type = "zfs";
                pool = "zroot";
              };
            };
          };
        };
      };
    };

    zpool.zroot = {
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
        "root" = {
          type = "zfs_fs";
          mountpoint = "/";
          postCreateHook = "zfs list -t snapshot -H -o name | grep -E '^zroot/root@blank$' || zfs snapshot zroot/root@blank";
        };
        "nix" = {
          type = "zfs_fs";
          mountpoint = "/nix";
        };
        "persist" = {
          type = "zfs_fs";
          mountpoint = "/persist";
          options.mountpoint = "/persist";
          mountOptions = [ "zfsutil" ];
        };
      };
    };
  };
}
