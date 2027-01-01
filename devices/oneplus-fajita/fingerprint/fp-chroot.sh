#!/bin/sh
# Bring-up runner for the 6T fingerprint stack: runs one command inside the
# vendor chroot (/var/lib/wildos-fp/android) in its own mount namespace,
# with only what OnePlus's HAL, Qualcomm's gatekeeper and qseecomd reach for:
#   /dev          a tmpfs with goodix_fp, qseecom, ion, the touchscreen and
#                 the usual nodes
#   /sys          a tmpfs with stand-ins for OnePlus's panel and touch files
#                 (the HAL writes hbm, notify_dim, aod and the backlight;
#                 FP_SYSDIR keeps them after the run to see what it wrote)
#   /mnt/vendor/persist   the persist partition, read-only
#   properties    from the build.prop files, through the Pixel's shim
#
# With FP_QSEECOMD=1, qseecomd (the trusted apps' storage: the RPMB, the ssd
# partition and persist/data) starts first in the same sandbox, and persist
# is writable: the routine writes OxygenOS made, which were allowed on
# 2026-12-05 so gatekeeper can give the token enrolling needs. Never RPMB
# key provisioning: wildos_qsee refuses the service commands that do it.
# Root only.
#   fp-chroot.sh /test/fp-hal-probe /vendor/lib64/hw/goodix.fod.sdm845.so enum 5
#   FP_QSEECOMD=1 fp-chroot.sh /test/fajita-fp-bridge --hbm /sys/hbm
set -eu

ROOT=${FP_ROOT:-/var/lib/wildos-fp/android}
SYSDIR=${FP_SYSDIR:-/run/wildos-fp-sys}
QSEECOMD=${FP_QSEECOMD:-0}
SOC=devices/platform/soc

exec unshare -m --propagation private sh -s "$@" <<EOF
set -eu
r=$ROOT

mount -t tmpfs -o mode=0755,nosuid dev \$r/dev
for n in null zero full random urandom tty goodix_fp qseecom ion; do
    [ -e /dev/\$n ] && touch \$r/dev/\$n && mount --bind /dev/\$n \$r/dev/\$n
done
mkdir -p \$r/dev/socket/wildos-fp \$r/dev/input
# The bridge reads the touchscreen for a finger on the sensor circle.
mount --bind /dev/input \$r/dev/input

if [ $QSEECOMD = 1 ]; then
    # The RPMB is the UFS RPMB well-known LUN, which qseecomd's librpmb
    # finds by trying /dev/sgN; the secure storage partition is ssd.
    for s in /dev/sg[0-9]*; do
        touch \$r\$s && mount --bind \$s \$r\$s
    done
    # Its UFS descriptor queries go here through the shim (mainline has no
    # UFS_IOCTL_QUERY).
    mkdir -p \$r/dev/bsg
    touch \$r/dev/bsg/ufs-bsg0 && mount --bind /dev/bsg/ufs-bsg0 \$r/dev/bsg/ufs-bsg0
    # librpmb reads where bootdevice points to tell UFS ("ufshc") from eMMC.
    ufs=/dev/block/platform/soc/1d84000.ufshc
    mkdir -p \$r\$ufs/by-name
    ln -s \$ufs \$r/dev/block/bootdevice
    ssd=\$(readlink -f /dev/disk/by-partlabel/ssd)
    touch \$r/dev/block/ssd && mount --bind \$ssd \$r/dev/block/ssd
    ln -s /dev/block/ssd \$r\$ufs/by-name/ssd
fi

mount -t proc proc \$r/proc

mkdir -p $SYSDIR
dsi=$SYSDIR/$SOC/ae00000.qcom,mdss_mdp/drm/card0/card0-DSI-1
mkdir -p \$dsi $SYSDIR/$SOC/ae00000.qcom,mdss_mdp/backlight/panel0-backlight \\
    $SYSDIR/$SOC/a90000.i2c/i2c-4/4-0020 $SYSDIR/$SOC/soc:fingerprint_detect $SYSDIR/devices/soc0
for f in hbm notify_dim aod; do [ -e \$dsi/\$f ] || echo 0 > \$dsi/\$f; done
[ -e $SYSDIR/$SOC/ae00000.qcom,mdss_mdp/backlight/panel0-backlight/brightness ] ||
    cat /sys/class/backlight/*/brightness > $SYSDIR/$SOC/ae00000.qcom,mdss_mdp/backlight/panel0-backlight/brightness
echo 0 > $SYSDIR/$SOC/a90000.i2c/i2c-4/4-0020/tp_gesture_touch_hold
# This unit is Goodix; OnePlus's detect pin logic reads it as Silead.
echo 4 > $SYSDIR/$SOC/soc:fingerprint_detect/sensor_version
for f in family machine revision soc_id; do cat /sys/devices/soc0/\$f > $SYSDIR/devices/soc0/\$f 2>/dev/null || true; done
mount --bind $SYSDIR \$r/sys
# The bridge tells the Goodix driver about the finger and the lit sensor
# through these two, and lights the panel through hbm, so they are the
# real files.
fp=devices/platform/fingerprint
mkdir -p \$r/sys/\$fp
for f in touch ui_ready; do
    touch \$r/sys/\$fp/\$f
    mount --bind /sys/\$fp/\$f \$r/sys/\$fp/\$f
done
touch \$r/sys/hbm
mount --bind /sys/bus/mipi-dsi/devices/ae94000.dsi.0/hbm \$r/sys/hbm

mkdir -p \$r/mnt/vendor/persist
if [ $QSEECOMD = 1 ]; then
    mount -o rw,nosuid,nodev /dev/disk/by-partlabel/persist \$r/mnt/vendor/persist
else
    mount -o ro,noload /dev/disk/by-partlabel/persist \$r/mnt/vendor/persist 2>/dev/null ||
        mount -o ro /dev/disk/by-partlabel/persist \$r/mnt/vendor/persist
fi
mkdir -p \$r/persist
mount --bind \$r/mnt/vendor/persist \$r/persist

mkdir -p \$r/test/props
cat \$r/system/build.prop \$r/vendor/build.prop | grep -E '^[a-z]' |
    while IFS== read -r k v; do printf %s "\$v" > \$r/test/props/\$k; done
printf sdm845 > \$r/test/props/ro.hardware
printf fajita > \$r/test/props/ro.product.device

mkdir -p \$r/data/vendor_de/0/fpdata \$r/data/vendor/tzstorage \$r/data/misc/qsee
cd /
run() {
    env -i PATH=/system/bin:/vendor/bin \\
        LD_LIBRARY_PATH=/vendor/lib64:/system/lib64:/apex/com.android.art/lib64 \\
        LD_PRELOAD=/test/wildos-fp-shim.so \\
        OMAMOBILE_FP_PROPS=/test/props OMAMOBILE_FP_LOGLEVEL=\${FP_LOGLEVEL:-3} \\
        /usr/sbin/chroot \$r "\$@"
}
if [ $QSEECOMD = 1 ]; then
    rm -f \$r/test/props/vendor.sys.listeners.registered
    run /vendor/bin/qseecomd > /run/wildos-fp-qseecomd.log 2>&1 &
    # qseecomd says its listeners are up with this property, which keymaster
    # waits for; it only sets it once all ten have started, and four it
    # looks for (secure UI, SPU, GP request cancel, output protection) are
    # not part of this phone's stack. The storage ones keymaster needs are.
    for i in 1 2 3 4 5 6 7 8 9 10; do
        grep -q 'interrupt services: Started' /run/wildos-fp-qseecomd.log 2>/dev/null && break
        sleep 1
    done
    printf true > \$r/test/props/vendor.sys.listeners.registered
fi
run "\$@"
EOF
