#!/bin/sh
# The device overlay as a package would install it: directories 755, files
# 644, the few programs 755. A checkout on Windows gives everything 777,
# which systemd warns about and which would let any user rewrite udev rules.
set -e
for f in \
    /etc/initramfs-tools/conf.d/wildos-device.conf \
    /etc/initramfs-tools/modules \
    /etc/phosh/phoc.ini \
    /usr/lib/modules-load.d/oriole-camera.conf \
    /usr/lib/modules-load.d/oriole-power.conf \
    /usr/lib/modprobe.d/oriole-aoc.conf \
    /usr/lib/oriole-sensors/oriole_usf.py \
    /usr/lib/NetworkManager/conf.d/95-bcmdhd-unmanaged.conf \
    /usr/lib/systemd/sleep.conf.d/90-s2idle.conf \
    /usr/lib/systemd/system/oriole-bt-addr.service \
    /usr/lib/systemd/system/oriole-firmware.service \
    /usr/lib/systemd/system/oriole-haptics-cal.service \
    /usr/lib/systemd/system/oriole-speaker-setup.service \
    /usr/lib/systemd/system/alsa-restore.service.d/oriole.conf \
    /usr/lib/systemd/system/alsa-state.service.d/oriole.conf \
    /usr/share/alsa/ucm2/conf.d/aoc-snd-card/aoc-snd-card.conf \
    /usr/share/alsa/ucm2/Google/oriole/HiFi.conf \
    /usr/share/alsa/ucm2/Google/oriole/VoiceCall.conf \
    /usr/share/wireplumber/wireplumber.conf.d/90-oriole-aoc.conf \
    /usr/lib/systemd/system/oriole-sensorproxy.service \
    /usr/lib/systemd/system/oriole-usf.service \
    /usr/lib/systemd/system/iio-sensor-proxy.service.d/oriole-sensors.conf \
    /usr/lib/systemd/system/run-oriole-persist.mount \
    /usr/lib/systemd/system/wildos-usb-bridge.service \
    /usr/lib/tmpfiles.d/oriole-cpufreq.conf \
    /usr/lib/udev/rules.d/61-oriole-stock-ro.rules \
    /usr/lib/udev/rules.d/71-oriole-haptics.rules \
    /usr/lib/udev/rules.d/72-oriole-bluetooth.rules \
    /usr/lib/udev/rules.d/90-oriole-camera.rules \
    /usr/lib/udev/rules.d/90-oriole-audio.rules \
    /usr/share/dbus-1/system.d/oriole-sensorproxy.conf \
    /usr/share/oriole-sensors/reg-order \
    /usr/share/wireplumber/wireplumber.conf.d/90-oriole-camera.conf; do
    chmod 0644 "$f"
done
for f in \
    /etc/initramfs-tools/hooks/wildos-oriole \
    /etc/initramfs-tools/scripts/init-top/wildos-oriole-parts \
    /etc/initramfs-tools/scripts/init-top/wildos-usb-console \
    /usr/lib/wildos/oriole-haptics-cal \
    /usr/lib/wildos/oriole-bt-addr \
    /usr/lib/wildos/oriole-usb-bridge \
    /usr/lib/systemd/system-sleep/oriole-bcmdhd-sleep \
    /usr/libexec/oriole-firmware \
    /usr/libexec/oriole-sensorproxy \
    /usr/libexec/oriole-usf-setup \
    /usr/libexec/oriole-speaker-setup; do
    chmod 0755 "$f"
done
for d in /etc/initramfs-tools /etc/initramfs-tools/conf.d /etc/initramfs-tools/hooks \
    /etc/initramfs-tools/scripts /etc/initramfs-tools/scripts/init-top /etc/phosh \
    /usr/lib/modules-load.d /usr/lib/NetworkManager/conf.d /usr/lib/systemd/sleep.conf.d \
    /usr/lib/udev/rules.d /usr/lib/wildos /usr/lib/tmpfiles.d \
    /usr/lib/modprobe.d /usr/lib/oriole-sensors /usr/libexec /usr/share/oriole-sensors \
    /usr/lib/systemd/system/iio-sensor-proxy.service.d /usr/share/dbus-1/system.d \
    /usr/share/wireplumber /usr/share/wireplumber/wireplumber.conf.d \
    /usr/lib/systemd/system/alsa-restore.service.d /usr/lib/systemd/system/alsa-state.service.d \
    /usr/share/alsa /usr/share/alsa/ucm2 /usr/share/alsa/ucm2/conf.d /usr/share/alsa/ucm2/conf.d/aoc-snd-card \
    /usr/share/alsa/ucm2/Google /usr/share/alsa/ucm2/Google/oriole; do
    chmod 0755 "$d"
done
