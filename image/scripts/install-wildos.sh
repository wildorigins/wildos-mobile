#!/bin/sh
# Installs our packages (built by tools/build.sh packages) and what the
# encrypted root needs to unlock at boot.
set -e
export DEBIAN_FRONTEND=noninteractive

# Every package that touches the initramfs would rebuild it, two minutes a
# time under emulation. It is built once, at the end, by update-initramfs.sh,
# which takes this stand-in away again.
dpkg-divert --local --rename --divert /usr/sbin/update-initramfs.wildos-real --add /usr/sbin/update-initramfs
printf '#!/bin/sh\nexit 0\n' > /usr/sbin/update-initramfs
chmod 0755 /usr/sbin/update-initramfs

# libcamera-dev is only for building against our libcamera. oriole-modem
# (wild-cbd, D110) boots the Pixel's modem and goes on the Pixel only: $1 is
# the image's RAUC compatible, wildos-mobile-<device>.
skip="-e /libcamera-dev_"
case "${1:-}" in *-google-oriole) ;; *) skip="$skip -e /oriole-modem_" ;; esac
# What the system extensions bring (image/extensions/*.list) is never in
# the system image, and neither are their development and tool packages.
for p in wildos-android waydroid python3-gbinder libgbinder1 libgbinder-dev libgbinder-tools \
         libglibutil1 libglibutil-dev; do
    skip="$skip -e /${p}_"
done
# shellcheck disable=SC2086
debs="$(ls /var/cache/wildos-debs/*.deb | grep -v $skip)"

# shellcheck disable=SC2086
apt-get install -y --no-install-recommends $debs cryptsetup-initramfs
rm -rf /var/cache/wildos-debs
