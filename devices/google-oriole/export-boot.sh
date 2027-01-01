#!/bin/sh
# Copies the boot files out of the build for tools/wild-release: the LZ4
# kernel (what U-Boot's unlz4l takes), the initramfs, the oriole device tree
# and the command line.
set -e
image="$1"
kernel="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
initrd="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)"
release="${kernel##*/vmlinuz-}"
cp "$kernel" "$ARTIFACTDIR/$image.vmlinuz"
cp "$initrd" "$ARTIFACTDIR/$image.boot-initrd"
cp "$ROOTDIR/usr/lib/linux-image-$release/gs101-oriole.dtb" "$ARTIFACTDIR/$image.dtb"
cp "$ROOTDIR/boot/cmdline.txt" "$ARTIFACTDIR/$image.boot-cmdline"
