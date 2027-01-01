#!/bin/sh
# The Pixel's data partition is wild-data, inside the GPT that lives in the
# userdata partition (device.conf), not userdata itself: the initramfs maps
# that GPT (scripts/init-top/wildos-oriole-parts) and udev names its
# partitions like any other.
set -e

sed -i 's#/dev/disk/by-partlabel/userdata#/dev/disk/by-partlabel/wild-data#' /etc/crypttab
grep -q wild-data /etc/crypttab

conf=/usr/lib/wildos/update/data.conf
echo 'DATA=/dev/disk/by-partlabel/wild-data' >> "$conf"

# Erase all data destroys the same partition.
sed -i 's#/dev/disk/by-partlabel/userdata#/dev/disk/by-partlabel/wild-data#' \
    /usr/lib/wildos/update/factory-reset
grep -q wild-data /usr/lib/wildos/update/factory-reset
