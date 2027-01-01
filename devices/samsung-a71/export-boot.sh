#!/bin/sh
# Copies the boot files out of the build for tools/wild-release: the
# gzip kernel with the A71's device tree appended, the initramfs and
# the command line.
#
# TODO (Stage 2): how Samsung's ABL on this phone selects and loads
# the device tree (appended DTB vs. the dtbo partition's overlay —
# the stock setup splits them, and the port's install blanks dtbo,
# see the porting spec §B.4) is unverified. This follows the
# fajita/gemini appended-DTB shape until the stock boot image has
# been analysed; do not treat it as confirmed for this bootloader.
set -e
image="$1"
kernel="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
initrd="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)"
release="${kernel##*/vmlinuz-}"
cat "$kernel" "$ROOTDIR/usr/lib/linux-image-$release/qcom/sm7150-samsung-a715f.dtb" > "$ARTIFACTDIR/$image.vmlinuz"
cp "$initrd" "$ARTIFACTDIR/$image.boot-initrd"
cp "$ROOTDIR/boot/cmdline.txt" "$ARTIFACTDIR/$image.boot-cmdline"
