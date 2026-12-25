#!/bin/sh
# The device overlay as a package would install it: directories 755, files
# 644, the few programs 755. A checkout on Windows gives everything 777.
set -e
for f in \
    /etc/initramfs-tools/conf.d/wildos-device.conf \
    /etc/initramfs-tools/modules \
    /usr/lib/systemd/system/wildos-usb-bridge.service \
    /usr/lib/systemd/system/crosshatch-firmware-links.service \
    /usr/lib/systemd/system/crosshatch-firmware-links.path \
    /usr/lib/systemd/system/wildos-rtc-offset.service \
    /usr/lib/systemd/system/wildos-rtc-offset-sync.path \
    /usr/lib/systemd/system/wildos-rtc-offset-sync.service \
    /usr/lib/systemd/system/81voltd.service.d/qrtr.conf \
    /usr/lib/systemd/system/qcom-modem-setup.service.d/wildos.conf \
    /usr/lib/wildos/performance.d/device.conf \
    /usr/share/droid-juicer/configs/google,crosshatch.toml; do
    chmod 0644 "$f"
done
for f in \
    /etc/initramfs-tools/scripts/init-top/wildos-usb-console \
    /usr/lib/wildos/crosshatch-usb-bridge \
    /usr/lib/wildos/crosshatch-firmware-links \
    /usr/lib/wildos/rtc-offset; do
    chmod 0755 "$f"
done
for d in /etc/initramfs-tools /etc/initramfs-tools/conf.d /etc/initramfs-tools/scripts \
    /etc/initramfs-tools/scripts/init-top /usr/lib/wildos /usr/lib/wildos/performance.d \
    /usr/lib/systemd/system/81voltd.service.d /usr/lib/systemd/system/qcom-modem-setup.service.d \
    /usr/share/droid-juicer /usr/share/droid-juicer/configs; do
    chmod 0755 "$d"
done
