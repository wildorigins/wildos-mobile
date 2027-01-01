#!/bin/sh
# Builds the virtual phones' bootloader (./init) into a small initramfs, in
# the image chroot so its programs match the image's architecture. Written
# to /var/tmp/wildos-bootloader.initrd for the device's export-boot.sh.
#   build.sh SIGNING_CERT
set -e
export DEBIAN_FRONTEND=noninteractive

here=$(dirname "$0")
cert="$1"
out=/var/tmp/wildos-bootloader.initrd

# kexec is only needed to build this; it does not stay in the image.
apt-get install -y -q --no-install-recommends kexec-tools busybox cpio >/dev/null

dest=$(mktemp -d)
version=$(find /lib/modules -mindepth 1 -maxdepth 1 -printf '%f\n' | sort -V | tail -n1)
modules=/lib/modules/$version

# A program and the libraries it loads, at the same paths.
copy_bin() {
    mkdir -p "$dest/bin"
    cp -L "$1" "$dest/bin/$(basename "$1")"
    ldd "$1" 2>/dev/null | grep -o '/[^ ]*' | while read -r lib; do
        mkdir -p "$dest$(dirname "$lib")"
        cp -L "$lib" "$dest$lib"
    done
}

mkdir -p "$dest/etc" "$dest/dev" "$dest/proc" "$dest/sys" "$dest/tmp"
for p in /usr/bin/busybox /usr/sbin/kexec /usr/sbin/sfdisk /usr/bin/openssl; do
    copy_bin "$p"
done
cp /usr/lib/wildos/update/slot "$dest/bin/slot"
chmod 0755 "$dest/bin/slot"

# The disk driver and what it needs (virtio_pci is built in on some
# kernels; virtio_mmio is the arm64 virt machine's).
for m in virtio_pci virtio_mmio virtio_blk; do
    modprobe --set-version="$version" --ignore-install --show-depends "$m" 2>/dev/null \
        | sed -n 's/^insmod \([^ ]*\).*/\1/p'
done | sort -u | while read -r ko; do
    mkdir -p "$dest$(dirname "$ko")"
    cp "$ko" "$dest$ko"
done
mkdir -p "$dest$modules"
for f in modules.order modules.builtin modules.builtin.modinfo; do
    [ -f "$modules/$f" ] && cp "$modules/$f" "$dest$modules/"
done
depmod -b "$dest" "$version"

openssl x509 -in "$cert" -pubkey -noout > "$dest/etc/wildos-boot.pem"
cp "$here/init" "$dest/init"
chmod 0755 "$dest/init"

(cd "$dest" && find . | LC_ALL=C sort | cpio --quiet -o -H newc --reproducible) | zstd -q -19 > "$out"
rm -rf "$dest"
apt-get purge -y -q kexec-tools >/dev/null
echo "bootloader: $(stat -c %s "$out") bytes"
