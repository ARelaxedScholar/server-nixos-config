# swagwatch-engine — SSD replacement runbook

**Situation.** The OS/boot SSD (`ata-SSD_HB202409900900016861`, 128 GB SATA) is
failing: read errors on `zroot`, 400–410 s `fsync()` stalls. The replacement is
a **Samsung PM883 480 GB** 2.5" SATA SSD (enterprise PLP). `/mnt/data` (vault,
Docker root, `swagwatch-engine`) lives on the separate 4 TB IronWolf
`ST4000VN006` and is **not** the failing disk.

**Non-negotiables**

- [ ] Copy `/persist/etc/secrets/data_drive.key` off the old `zroot` **before**
      anything is wiped. The 4 TB drive is LUKS-locked by that key, and the
      only other copy is inside `datapool/backups/persist_mirror` — on the
      drive the key unlocks. Lose the key, lose the 4 TB.
- [ ] Back up `/persist` (secrets, Postgres, `/home/user`, `~/.hermes`) off the
      old SSD.
- [ ] Never run disko against `disko.nix`. It formats **both** disks. Use
      `disko-os.nix` (OS disk only).
- [ ] Keep `networking.hostId = "b4dc0ff3"`, the pool names (`zroot`,
      `datapool`) and dataset names (`zroot/root`, `zroot/nix`,
      `zroot/persist`, `datapool/storage`).

**Already mid-swap?** The key is the only thing that cannot be regenerated. If
the old SSD is out, reattach it (SATA or USB→SATA; it does not need to boot)
and copy `/persist/etc/secrets/data_drive.key` before anything writes to it.
If that file is gone and no USB/`/persist` copy exists, the 4 TB drive cannot
be unlocked — stop and say so rather than reinstalling over it.

**Repo state for this swap**

- `hosts/swagwatch-engine/disko-os.nix` — OS-only layout: ESP (GPT label
  `ESP`), 16 GiB swap (`swap`), LUKS (`os_crypt`) → `zroot`. The device is the
  PM883's serial (`S45PNC1RC62082`); confirm it matches before running disko
  (step 4).
- `hosts/swagwatch-engine/disko.nix` — imports `disko-os.nix`, adds the 4 TB
  drive + `datapool`. Not used for the reinstall.
- `hosts/swagwatch-engine/default.nix` — swap is the disko partition (no zvol
  entry). The 4 TB's `crypted_data` is pinned to its by-id `-part1`. disko
  addresses the OS partitions by GPT label (`ESP`, `swap`, `os_crypt`), so
  boot does not depend on the SSD's serial.

---

## 0. Gather

- LUKS passphrase for `crypted_os` (and one for `crypted_data`, if one exists).
- NixOS installer USB (nixos-unstable; must be able to reach the network).
- A second USB stick (or the laptop) for the `/persist` + key copy.
- Monitor + keyboard on the server (no remote access once the old disk is out).
- Optional: USB→SATA adapter for reading the old SSD after removal.

---

## 1. Rescue `/persist` and the data-drive key

### 1a. Old system still boots

```bash
sudo tar -C / --acls --xattrs -czf "/mnt/data/persist-$(date +%F).tar.gz" persist
sudo cp /persist/etc/secrets/data_drive.key /mnt/data/data_drive.key
ls -l /mnt/data/data_drive.key

# unpushed work lives on the 4 TB, but check anyway
git -C /mnt/data/swagwatch-engine status --short
git -C /mnt/data/swagwatch-engine log --oneline @{u}..
```

Copy both files to the laptop/USB **now** (do not rely on the 4 TB alone):

```bash
# from the laptop
scp user@100.100.13.9:/mnt/data/persist-*.tar.gz ~/server-persist-backup.tar.gz
scp user@100.100.13.9:/mnt/data/data_drive.key ~/server-data_drive.key
```

### 1b. Old system will not boot

Boot the installer USB, then:

```bash
lsblk -o NAME,MODEL,SERIAL,SIZE,TRAN
ls -l /dev/disk/by-id/ | grep -i 'SSD_HB'

# the LUKS container is a *partition*, not the disk
sudo cryptsetup luksOpen /dev/disk/by-id/ata-SSD_HB202409900900016861-part2 crypted_os
sudo zpool import -f -R /run/oldroot zroot
sudo zfs mount -a

sudo tar -C /run/oldroot --acls --xattrs -czf /tmp/persist-backup.tar.gz persist
sudo cp /run/oldroot/persist/etc/secrets/data_drive.key /tmp/data_drive.key
```

If `-part2` is not the LUKS partition, list them:
`lsblk -f /dev/disk/by-id/ata-SSD_HB202409900900016861`.

Copy `/tmp/persist-backup.tar.gz` and `/tmp/data_drive.key` to a USB stick, then
verify the archive really contains the secrets:

```bash
tar -tzf /tmp/persist-backup.tar.gz | grep -E \
  'etc/secrets/(data_drive.key|root-password|user-password|hermes.env|animus.env|watchtower.env|uriel.env|soul.md|vastai.env)'
```

---

## 2. Swap the drive

1. Power off, unplug.
2. Replace the 2.5" SATA SSD with the PM883. Leave the 4 TB IronWolf on its
   existing port/cable.
3. Note which port each disk is on.

---

## 3. Boot the installer and identify the new disk

Boot the NixOS USB in UEFI mode (disable Secure Boot if the firmware objects),
connect network, then:

```bash
lsblk -o NAME,MODEL,SERIAL,SIZE,TRAN
ls -l /dev/disk/by-id/ | grep -iE 'MZ7LH480|SAMSUNG_SSD_PM883'
```

Expected form: `ata-SAMSUNG_MZ7LH480HAHQ-00005_<SERIAL>` (480 GB). Confirm the
4 TB is still `ata-ST4000VN006-3CW104_ZW6365MF` and that its LUKS container is
partition 1 (the initrd opens `...-part1`; `default.nix` pins it there):

```bash
lsblk -o NAME,SIZE,PARTLABEL /dev/disk/by-id/ata-ST4000VN006-3CW104_ZW6365MF
```

Check the new drive is healthy before trusting it:

```bash
sudo smartctl -a /dev/disk/by-id/ata-SAMSUNG_MZ7LH480HAHQ-00005_<SERIAL> \
  | grep -E 'Reallocated|Power_On|Percentage_Used|Media and Data'
```

---

## 4. Prepare the repo for disko

Copy the working tree from the laptop (a `git clone` is not enough: `flake.nix`
is untracked), then confirm `disko-os.nix` already names the PM883:

```bash
cd /path/to/server-nixos-config
grep -n 'device =' hosts/swagwatch-engine/disko-os.nix
# expect exactly: ...ata-SAMSUNG_MZ7LH480HAHQ-00005_S45PNC1RC62082"
ls -l /dev/disk/by-id/ | grep S45PNC1RC62082     # and that it exists
```

This value is only used when disko creates the pool — booting the installed
system uses the GPT labels, so it does not have to match anything at runtime.

---

## 5. Format the OS disk only

```bash
sudo nix --experimental-features 'nix-command flakes' run \
  github:nix-community/disko/latest -- \
  --mode destroy,format,mount ./hosts/swagwatch-engine/disko-os.nix
```

Creates and mounts under `/mnt`: `/mnt/boot` (vfat), the swap partition, and
`/mnt`, `/mnt/nix`, `/mnt/persist` (zroot datasets).

Confirm the 4 TB was untouched:

```bash
lsblk -f
sudo zpool list          # datapool must NOT be imported yet
```

---

## 6. Restore `/persist`

### Option A — from the USB tar (preferred: newest data)

```bash
sudo tar -C /mnt --acls --xattrs -xzf /path/to/persist-backup.tar.gz
```

### Option B — from the 4 TB mirror (up to a day stale)

Needs the data-drive key, so put `data_drive.key` in place first (from the USB).

```bash
sudo mkdir -p /mnt/persist/etc/secrets
sudo cp /path/to/data_drive.key /mnt/persist/etc/secrets/data_drive.key
sudo chmod 600 /mnt/persist/etc/secrets/data_drive.key

sudo cryptsetup luksOpen \
  --key-file /mnt/persist/etc/secrets/data_drive.key \
  --keyfile-size 2048 \
  /dev/disk/by-id/ata-ST4000VN006-3CW104_ZW6365MF-part1 crypted_data
sudo zpool import -N datapool

sudo mkdir -p /run/persist-mirror
sudo zfs set mountpoint=/run/persist-mirror canmount=noauto datapool/backups/persist_mirror
sudo zfs mount datapool/backups/persist_mirror
sudo rsync -aHAX --delete /run/persist-mirror/ /mnt/persist/
sudo zfs set mountpoint=none canmount=off datapool/backups/persist_mirror
```

Verify everything the NixOS build reads at evaluation time is present:

```bash
for f in data_drive.key root-password user-password hermes.env animus.env \
         watchtower.env uriel.env soul.md vastai.env \
         animus-minio-credentials initrd/ssh_host_ed25519_key; do
  sudo test -s "/mnt/persist/etc/secrets/$f" \
    && echo "ok   $f" || echo "MISSING $f"
done
```

A `MISSING` line will fail the build (these are `path`-typed options), so fix
it before step 7.

---

## 7. Install NixOS

The flake has local-path inputs that must exist at their **absolute** paths on
the installer, because that is where `nixos-install` evaluates the flake:

- `/mnt/data/swagwatch-engine` → mount the data pool there
- `/home/user/workspace/forge` → bind the restored home there
- `/persist/...` → bind the restored persist there (the build reads the
  secrets above at evaluation time; without this it fails with
  `path '/persist/...' does not exist`)

```bash
sudo mkdir -p /mnt/data
sudo mount -t zfs datapool/storage /mnt/data          # skip if already mounted

sudo mkdir -p /persist
sudo mount --bind /mnt/persist /persist

sudo mkdir -p /home/user
sudo mount --bind /mnt/persist/home/user /home/user
```

Then build+install (from the repo copy made in step 4). `watchtower` and
`uriel` are private GitLab SSH inputs; reuse the restored user's SSH config,
or point `GIT_SSH_COMMAND` straight at the key if there is no config:

```bash
cd /path/to/server-nixos-config

sudo -E env \
  NIX_CONFIG='experimental-features = nix-command flakes' \
  GIT_SSH_COMMAND='ssh -F /home/user/.ssh/config -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new' \
  nixos-install --flake .#swagwatch-engine --no-root-password
```

If a GitLab input cannot be fetched, fix the SSH key/host key and re-run — the
command is idempotent. Do not change the storage layout to make it build.

---

## 8. First boot and verification

```bash
sudo reboot
```

`crypted_os` prompts for the passphrase; the 4 TB should unlock by itself from
`/data_drive.key`. After login:

```bash
systemctl --failed
zpool status -x        # zroot ONLINE, no read/write/cksum errors
zfs list
findmnt -t zfs,vfat    # /, /nix, /persist, /boot, /mnt/data
swapon --show          # the 16 GiB partition, not a zvol
df -h / /nix /persist /mnt/data
```

Then the services that used to freeze:

```bash
systemctl status postgresql docker tailscaled \
  hermes-gateway hermes-midas-gateway hermes-musa-gateway
journalctl -p err -b --no-pager | tail -50
sudo smartctl -a /dev/disk/by-id/ata-SAMSUNG_MZ7LH480HAHQ-00005_<SERIAL>
```

---

## 9. Afterwards

Update the by-id in the **persisted** repo (so the next disko run is correct)
and commit the flake, which is currently untracked:

```bash
cd ~/Documents/server-nixos-config
$EDITOR hosts/swagwatch-engine/disko-os.nix   # new by-id
nix flake lock
git add flake.nix flake.lock hosts/swagwatch-engine docs
git commit -m 'swagwatch-engine: PM883 SSD, OS-only disko, swap on partition'
```

Resume the agent loops once the new pool is proven stable (the pause command
timed out against the old disk, so check whether they are actually paused):

```bash
hermes cron list
hermes cron resume 1ff386581aaf
hermes cron resume a1d5097aa4dd   # subcommand may be `unpause`; see --help
```

Finally, the stray empty files at the repo root (`Ariel`, `Midas`, `Musa`,
`Uriel`) and `ystemctl show hermes-agent.service ...` are leftovers from a
mis-typed redirect; they can be deleted.

---

## Alternative: clone the old disk instead of reinstalling

Only if the old SSD still reads and you want to skip the rebuild. It preserves
everything, but it is slower and carries over any latent corruption. Do **not**
import the old pool while cloning: a byte-for-byte copy also copies the pool
GUID, and ZFS refuses to import two disks with the same GUID.

```bash
# 1. installer, old and new disks attached, zroot NOT imported
sudo ddrescue -f -n /dev/disk/by-id/ata-SSD_HB202409900900016861 \
  /dev/disk/by-id/ata-SAMSUNG_MZ7LH480HAHQ-00005_<SERIAL> /root/rescue.map
sudo ddrescue -f -r3 /dev/disk/by-id/ata-SSD_HB202409900900016861 \
  /dev/disk/by-id/ata-SAMSUNG_MZ7LH480HAHQ-00005_<SERIAL> /root/rescue.map

# 2. power off, remove the old SSD, boot the installer again (clone only)
NEW=/dev/disk/by-id/ata-SAMSUNG_MZ7LH480HAHQ-00005_<SERIAL>
sudo sgdisk -e "$NEW"                    # move backup GPT to the end of 480 GB
sudo sgdisk -c 1:ESP -c 2:os_crypt "$NEW"   # labels the rebuilt config expects

# 3. grow LUKS (still partition 2) and the pool
sudo parted "$NEW" resizepart 2 100%
sudo cryptsetup luksOpen "$NEW-part2" crypted_os
sudo zpool import -N zroot
sudo zpool online -e zroot /dev/mapper/crypted_os
sudo zpool export zroot
sudo cryptsetup close crypted_os
```

Then remove the installer and boot the clone. The firmware entry survives
because ddrescue copied the disk/partition GUIDs; if it does not, boot the
installer and run `nixos-install --root /mnt` against the clone to rewrite the
EFI entry.

With this path the system has **no swap partition** (the clone keeps the old
two-partition layout), while `disko-os.nix` describes three. That is fine as
long as you do **not** run disko again; boot uses the GPT labels. Reinstalling
later gets the swap partition.

If the clone does not even reach the LUKS prompt, the old initrd was built with
a `by-id` device path that no longer exists on the new serial. Boot the
installer, import the cloned `zroot`, `nixos-enter --root /mnt`, then
`nixos-rebuild boot --install-bootloader` with this repo — it regenerates the
initrd from the GPT labels.

---

## Appendix: what actually broke during the 2026-12 reinstall

Recorded so the next rebuild does not rediscover them:

- **Root-owned evaluation vs. user-owned repos.** `nixos-install`/`nixos-rebuild`
  run as root, and libgit2 refuses to open `/mnt/data/swagwatch-engine` when it
  is owned by `user` (and Nix disables `safe.directory` via git config). Either
  build as `user` and activate as root, or temporarily `chown -R root` the repo.
- **`minio` was removed from nixpkgs**; the only consumer was animus, which was
  removed entirely (DB/role dropped, data backed up under
  `/persist/var/backups/animus-removal-*`).
- **`llvmPackages_18` was removed from unstable.** Do not let the engine follow
  nixpkgs (`swagwatch-engine.inputs.nixpkgs.follows` must stay removed); it pins
  its own nixpkgs that still has LLVM 18.
- **Pure-eval path literals** like `envFile = /persist/...` fail; use quoted
  strings (`"/persist/..."`).
- **Engine source filter** must keep `src/routes/market_issuer_registry.json`
  (`include_str!` needs it) — committed in `36089bb`.
- **forge's flake** needs `sqlite` in `buildInputs`; its CLI also dropped
  `--real-vast`, so the reaper unit only passes `--dry-run`.
- **Postgres after a glibc change**: `ALTER DATABASE <db> REFRESH COLLATION
  VERSION` for `postgres`, `template1`, and each app DB before `CREATE
  DATABASE` will work; restored roles may have NULL passwords, so set them from
  the matching `.env` files.
- **`/etc/systemd/system.control` units** are restored by
  `/mnt/data/swagwatch-embedding-batches/.../restore_services.py`; they briefly
  carried old store paths. The remote-engine overrides now live in
  `services/remote-engine.nix`, and the embedding timers are disabled until the
  `forge submit` ledger bug (`runs.job_spec_path` NOT NULL) is fixed.
- **midas/musa hermes profiles no longer exist** (not on disk, not in the
  mirror), so their gateway units were removed rather than restart-looping.

