#!/bin/sh
# Copies the boot files out of the build for tools/wild-release: the gzip
# kernel with the Pixel 3 XL's device tree appended, the initramfs and the
# command line.
#
# Upstream's sdm845-google-crosshatch.dts has no touchscreen; our kernel
# patch 0008 adds the XL's Samsung S6SY761. A phone without touch cannot
# get past the PIN screen, so the build stops if the tree lacks the node,
# or the kernel package lacks its driver (s6sy761), rather than make an
# image nobody can unlock.
set -e
image="$1"
kernel="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
initrd="$(find "$ROOTDIR/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)"
release="${kernel##*/vmlinuz-}"
dtb="$ROOTDIR/usr/lib/linux-image-$release/qcom/sdm845-google-crosshatch.dtb"
[ -f "$dtb" ] || { echo "export-boot: the kernel has no $dtb" >&2; exit 1; }
if ! grep -q 'samsung,s6sy761' "$dtb"; then
    echo "export-boot: $dtb has no touchscreen (samsung,s6sy761); see devices/google-crosshatch/README.md, \"Kernel\"" >&2
    exit 1
fi
if [ -z "$(find "$ROOTDIR/usr/lib/modules/$release" -name 's6sy761.ko*')" ]; then
    echo "export-boot: kernel $release has no touchscreen driver (s6sy761.ko); it needs CONFIG_TOUCHSCREEN_S6SY761=m" >&2
    exit 1
fi
cat "$kernel" "$dtb" > "$ARTIFACTDIR/$image.vmlinuz"
cp "$initrd" "$ARTIFACTDIR/$image.boot-initrd"
cp "$ROOTDIR/boot/cmdline.txt" "$ARTIFACTDIR/$image.boot-cmdline"
