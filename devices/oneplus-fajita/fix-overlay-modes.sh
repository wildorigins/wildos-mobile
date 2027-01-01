#!/bin/sh
# The device overlay as a package would install it: directories 755, files
# 644, the few programs 755. A checkout on Windows gives everything 777.
set -e
for f in \
    /etc/initramfs-tools/conf.d/wildos-device.conf \
    /etc/initramfs-tools/modules \
    /usr/lib/systemd/system/wildos-usb-bridge.service \
    /usr/lib/systemd/system/fajita-sensor-files.service \
    /usr/lib/systemd/system/fajita-modem-files.service \
    /usr/lib/systemd/system/81voltd.service.d/qrtr.conf \
    /usr/lib/systemd/system/hexagonrpcd.service.d/wildos.conf \
    /usr/lib/systemd/system/qcom-modem-setup.service.d/wildos.conf \
    /usr/lib/systemd/system/wildos-rtc-offset.service \
    /usr/lib/systemd/system/wildos-rtc-offset-sync.path \
    /usr/lib/systemd/system/wildos-rtc-offset-sync.service \
    /usr/lib/udev/rules.d/81-fajita-sensors.rules \
    /usr/lib/udev/rules.d/70-wildos-tap-to-wake.rules \
    /usr/lib/udev/rules.d/70-wildos-hall.rules \
    /usr/lib/udev/rules.d/99-wildos-partitions.rules \
    /usr/lib/modules-load.d/wildos-qsee.conf \
    /usr/lib/wildos/performance.d/device.conf; do
    chmod 0644 "$f"
done
for f in \
    /etc/initramfs-tools/scripts/init-top/wildos-usb-console \
    /usr/lib/wildos/fajita-usb-bridge \
    /usr/lib/wildos/fajita-sensor-files \
    /usr/lib/wildos/fajita-modem-files \
    /usr/lib/wildos/fajita-sensors-quiet \
    /usr/lib/wildos/rtc-offset; do
    chmod 0755 "$f"
done
for d in /etc/initramfs-tools /etc/initramfs-tools/conf.d /etc/initramfs-tools/scripts \
    /etc/initramfs-tools/scripts/init-top /usr/lib/wildos /usr/lib/wildos/performance.d \
    /usr/lib/systemd/system/81voltd.service.d /usr/lib/systemd/system/hexagonrpcd.service.d \
    /usr/lib/systemd/system/qcom-modem-setup.service.d \
    /usr/lib/udev /usr/lib/udev/rules.d /usr/lib/modules-load.d; do
    chmod 0755 "$d"
done
