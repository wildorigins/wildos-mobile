#!/bin/sh
# cryptsetup's initramfs hook looks devices up under /dev, which the build
# chroot only has once a devtmpfs is mounted (as in Mobian's recipe).
set -e
trap 'umount /dev' EXIT
mount -t devtmpfs none /dev
# install-wildos.sh put a stand-in here while the packages went in.
if [ -e /usr/sbin/update-initramfs.wildos-real ]; then
    rm /usr/sbin/update-initramfs
    dpkg-divert --local --rename --remove /usr/sbin/update-initramfs
fi
# Every file in the initramfs gets the kernel's date, so a release whose
# initramfs inputs did not change has the same initramfs as the one before,
# and an update does not download it again.
kernel="$(find /boot -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
SOURCE_DATE_EPOCH="$(stat -c %Y "$kernel")"
export SOURCE_DATE_EPOCH
# A kernel package without Debian's postinst hooks (the Pixel's, built by
# kernel/gs101/build.sh before it had them) leaves no initramfs to update.
for k in /boot/vmlinuz-*; do
    [ -e "/boot/initrd.img-${k#/boot/vmlinuz-}" ] || update-initramfs -c -k "${k#/boot/vmlinuz-}"
done
update-initramfs -u -k all

# The boot splash only shows if the initramfs carries our theme. Plymouth
# falls back to its text theme without a word when it cannot read the
# theme's name, and the panel then shows boot messages (the 6T, 2026-12-07).
for i in /boot/initrd.img-*; do
    lsinitramfs "$i" | grep -q '^usr/share/plymouth/themes/wildos/wildos.plymouth$' ||
        { echo "$i has no Wild OS boot splash" >&2; exit 1; }
done
