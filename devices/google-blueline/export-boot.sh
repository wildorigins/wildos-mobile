#!/bin/sh
# Copies the boot files out of the build for tools/wild-release: the gzip
# kernel with the Pixel 3's device tree appended, the initramfs and the
# command line.
#
# Mainline's sdm845-google-blueline.dts has no touchscreen node (only a
# comment where the ST FTS5 sits); sdm845-mainline's tree adds it. A phone
# without touch cannot get past the PIN screen, so the build stops if the
# kernel's tree lacks the node, or the kernel package lacks its driver
# (stmfts, CONFIG_TOUCHSCREEN_STMFTS=m), rather than make an image nobody
# can unlock.
set -e
image="$1"
kernel="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
initrd="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)"
release="${kernel##*/vmlinuz-}"
dtb="$ROOTDIR/usr/lib/linux-image-$release/qcom/sdm845-google-blueline.dtb"
[ -f "$dtb" ] || { echo "export-boot: the kernel has no $dtb" >&2; exit 1; }
if ! grep -q 'st,stmfts5' "$dtb"; then
    echo "export-boot: $dtb has no touchscreen (st,stmfts5); see devices/google-blueline/README.md, \"Kernel\"" >&2
    exit 1
fi
if [ -z "$(find "$ROOTDIR/usr/lib/modules/$release" -name 'stmfts.ko*')" ]; then
    echo "export-boot: kernel $release has no touchscreen driver (stmfts.ko); CONFIG_TOUCHSCREEN_STMFTS=m belongs in kernel/sdm845/wildos-sdm845.config" >&2
    exit 1
fi
cat "$kernel" "$dtb" > "$ARTIFACTDIR/$image.vmlinuz"
cp "$initrd" "$ARTIFACTDIR/$image.boot-initrd"
cp "$ROOTDIR/boot/cmdline.txt" "$ARTIFACTDIR/$image.boot-cmdline"
