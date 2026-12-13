#!/usr/bin/env bash
# swagwatch-engine: restore /persist from the 4 TB mirror and install NixOS.
#
# Run from the laptop while the installer is up, AFTER disko has formatted and
# mounted the new OS disk:
#
#   rsync -a docs/install-restore.sh nixos@<installer>:/tmp/
#   ssh -t nixos@<installer> 'sudo bash /tmp/install-restore.sh'
#
# Restore + verification only (no install):
#   ssh -t nixos@<installer> 'sudo SKIP_INSTALL=1 bash /tmp/install-restore.sh'
#
# Env overrides: KEY, REPO, DATA_DISK, SKIP_INSTALL, GIT_SSH_COMMAND.
set -euo pipefail

KEY=${KEY:-/tmp/data_drive.key}
DATA_DISK=${DATA_DISK:-/dev/disk/by-id/ata-ST4000VN006-3CW104_ZW6365MF}
REPO=${REPO:-/tmp/repo}
SKIP_INSTALL=${SKIP_INSTALL:-0}

step() { printf '\n\033[1;34m== %s\033[0m\n' "$*"; }
die() { printf '\n\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo bash $0)"

step "preconditions"
mountpoint -q /mnt || die "/mnt is not a mountpoint - run disko first"
zpool list zroot >/dev/null 2>&1 || die "zroot is not imported"
mountpoint -q /mnt/persist || die "/mnt/persist is not mounted - run disko first"
[[ -f "$REPO/flake.nix" ]] || die "$REPO/flake.nix missing - copy the repo first"
[[ -s "$KEY" ]] || die "$KEY missing; scp ~/server-data_drive.key to /tmp/"
[[ $(wc -c < "$KEY") -eq 2048 ]] || die "$KEY is not 2048 bytes"
echo "key: 2048 bytes"

step "unlock 4 TB data drive"
if ! cryptsetup status crypted_data >/dev/null 2>&1; then
  cryptsetup luksOpen --key-file "$KEY" --keyfile-size 2048 "$DATA_DISK-part1" crypted_data
fi
cryptsetup status crypted_data >/dev/null || die "crypted_data did not open"

step "import datapool"
if ! zpool list datapool >/dev/null 2>&1; then
  zpool import -N datapool || zpool import -N -f datapool
fi
zpool list datapool >/dev/null || die "datapool import failed"

step "mirror snapshots (newest first)"
zfs list -H -t snapshot -o name,creation -S creation -d1 datapool/backups/persist_mirror | head -3
NEWEST=$(zfs list -H -t snapshot -o name -S creation -d1 datapool/backups/persist_mirror | head -1)
[[ -n "$NEWEST" ]] || die "no snapshots under datapool/backups/persist_mirror"
echo "restoring from: $NEWEST"

step "restore /persist"
zfs set mountpoint=/run/persist-mirror canmount=noauto datapool/backups/persist_mirror || true
mkdir -p /run/persist-mirror
mountpoint -q /run/persist-mirror || zfs mount datapool/backups/persist_mirror
rsync -aHAX --delete /run/persist-mirror/ /mnt/persist/
umount /run/persist-mirror
zfs set mountpoint=none canmount=off datapool/backups/persist_mirror

step "verify restored secrets"
missing=0
for f in data_drive.key root-password user-password hermes.env animus.env \
         watchtower.env uriel.env soul.md vastai.env \
         animus-minio-credentials initrd/ssh_host_ed25519_key; do
  if [[ -s "/mnt/persist/etc/secrets/$f" ]]; then
    echo "  ok      $f"
  else
    echo "  MISSING $f" >&2
    missing=1
  fi
done
[[ $missing -eq 0 ]] || die "restore incomplete; fix the files above before installing"
sha256sum /mnt/persist/etc/secrets/data_drive.key

step "bind the paths the flake reads at evaluation time"
mkdir -p /mnt/data /persist /home/user
if ! mountpoint -q /mnt/data; then
  # datapool/storage has a ZFS-managed mountpoint (/mnt/data), so `mount -t zfs`
  # is rejected; use `zfs mount`, and fall back only for a legacy mountpoint.
  zfs mount datapool/storage 2>/dev/null || mount -t zfs datapool/storage /mnt/data
fi
mountpoint -q /mnt/data || die "/mnt/data did not mount"
mountpoint -q /persist || mount --bind /mnt/persist /persist
mountpoint -q /home/user || mount --bind /mnt/persist/home/user /home/user

if [[ $SKIP_INSTALL == 1 ]]; then
  step "SKIP_INSTALL=1 - stopping before nixos-install"
  exit 0
fi

step "make the restored SSH keys usable as root for the private flake inputs"
if [[ -d /home/user/.ssh ]]; then
  install -d -m 700 /root/.ssh
  cp -a /home/user/.ssh/. /root/.ssh/ 2>/dev/null || true
  chmod 600 /root/.ssh/* 2>/dev/null || true
fi

step "nixos-install"
cd "$REPO"
export NIX_CONFIG='experimental-features = nix-command flakes'
export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new}"
nixos-install --flake .#swagwatch-engine --no-root-password

step "clean shutdown of the imported data pool"
umount /mnt/data 2>/dev/null || true
zpool export datapool 2>/dev/null || true
cryptsetup close crypted_data 2>/dev/null || true

step "done"
echo "reboot when ready; the OS passphrase is the one set during disko"
