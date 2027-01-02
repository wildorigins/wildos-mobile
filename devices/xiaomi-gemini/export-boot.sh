#!/bin/sh
# Copies the boot files out of the build for tools/wild-release: the gzip
# kernel with the Mi 5's device tree appended (ABL picks the tree by the
# qcom,msm-id and qcom,board-id in it; gemini's mainline DTS carries
# qcom,msm-id = <246 0x30001> and qcom,board-id = <31 0>), the initramfs
# and the command line.
set -e
image="$1"
kernel="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
initrd="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)"
release="${kernel##*/vmlinuz-}"
cat "$kernel" "$ROOTDIR/usr/lib/linux-image-$release/qcom/msm8996-xiaomi-gemini.dtb" > "$ARTIFACTDIR/$image.vmlinuz"
cp "$initrd" "$ARTIFACTDIR/$image.boot-initrd"
cp "$ROOTDIR/boot/cmdline.txt" "$ARTIFACTDIR/$image.boot-cmdline"
