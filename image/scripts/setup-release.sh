#!/bin/sh
# Stamps the release into the system image: its version (os-release), the
# keys that may sign its updates, RAUC's slot layout and the update server.
#   setup-release.sh VERSION COMPATIBLE SLOT_BACKEND [SERVER] [BOOT_PART]
# BOOT_PART names the boot slots BOOT_PART_a and BOOT_PART_b: "boot" on
# phones whose bootloader loads the kernel, "wboot" on the Pixel 6, where
# boot_a and boot_b hold U-Boot and the kernel lives inside userdata.
set -e

version="$1"
compatible="$2"
backend="$3"
server="${4:-}"
bootpart="${5:-boot}"

release="$(readlink -f /usr/lib/os-release)"
sed -i '/^IMAGE_ID=/d; /^IMAGE_VERSION=/d' "$release"
printf 'IMAGE_ID=%s\nIMAGE_VERSION=%s\n' "$compatible" "$version" >> "$release"

# Certificates only: the signing key never enters the image build.
install -D -m 0644 /var/tmp/wildos-keys/update-ca.pem /usr/share/wildos/update/keyring.pem

mkdir -p /usr/lib/rauc /usr/lib/wildos/update/update.conf.d
cat > /usr/lib/rauc/system.conf <<EOT
# The A/B slots (docs/updates.md). The bootloader's slot bits are kept by
# /usr/lib/wildos/update/slot; RAUC's bootnames are the slot letters.
[system]
compatible=$compatible
bootloader=custom
mountprefix=/run/rauc
data-directory=/var/lib/rauc
bundle-formats=-plain

[keyring]
path=/usr/share/wildos/update/keyring.pem

[handlers]
bootloader-custom-backend=/usr/lib/wildos/update/rauc-backend

[slot.system.0]
device=/dev/disk/by-partlabel/system_a
type=raw
bootname=a

[slot.system.1]
device=/dev/disk/by-partlabel/system_b
type=raw
bootname=b

[slot.boot.0]
device=/dev/disk/by-partlabel/${bootpart}_a
type=raw
parent=system.0

[slot.boot.1]
device=/dev/disk/by-partlabel/${bootpart}_b
type=raw
parent=system.1
EOT

echo "SLOT_BACKEND=$backend" > /usr/lib/wildos/update/slot.conf
if [ -n "$server" ]; then
    echo "SERVER=$server" > /usr/lib/wildos/update/update.conf.d/50-device.conf
fi
