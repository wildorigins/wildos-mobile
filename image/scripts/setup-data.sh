#!/bin/sh
# The phone's root is its encrypted data partition (userdata): the
# initramfs unlocks it with the unlock screen, makes it on first start, and
# mounts the system image and /etc on it (docs/updates.md).
#   setup-data.sh PBKDF_MEMORY_KIB PBKDF_ITERATIONS KEYSCRIPT [KEYSCRIPT_ARG]
set -e

memory="$1"
iterations="$2"
keyscript="$3"
keyscript_arg="${4:-none}"

cat > /etc/fstab <<EOT
# The data partition is the root. The initramfs mounts the system image on
# /usr and this phone's /etc over the image's defaults.
/dev/mapper/data  /  ext4  defaults,noatime  0  1
EOT

# By name, not UUID: a new header is made on first start and after Erase
# all data. "initramfs" puts the entry in the initramfs even though the
# device does not exist while the image is built. no-read-workqueue: reads
# are decrypted where they complete instead of in a queue; on the 6T small
# reads went from 413 to 229 us. Writes keep theirs, without it they lose
# more than a third of their speed.
cat > /etc/crypttab <<EOT
data  /dev/disk/by-partlabel/userdata  $keyscript_arg  luks,discard,no-read-workqueue,initramfs,keyscript=$keyscript
EOT

# argon2id with a fixed cost rather than a benchmark: 256 MiB, 4 passes, 4
# lanes is about a second on a Snapdragon 845.
mkdir -p /usr/lib/wildos/update
printf 'PBKDF_MEMORY=%s\nPBKDF_ITERATIONS=%s\n' "$memory" "$iterations" > /usr/lib/wildos/update/data.conf

mkdir -p /etc/cryptsetup-initramfs
grep -qs '^CRYPTSETUP=y' /etc/cryptsetup-initramfs/conf-hook \
    || echo 'CRYPTSETUP=y' >> /etc/cryptsetup-initramfs/conf-hook
