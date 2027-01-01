#!/bin/sh
# Bring-up: puts the 6T's fingerprint stack in place on a fresh install, as
# root, from a tarball of the extracted vendor tree (tools/extract-
# fingerprint-vendor -d fajita, plus test/ with the bridge, shim and probes):
#   stage-fp.sh /tmp/fproot.tgz
# The trusted apps and cmnlib come from the phone's own modem partition.
# Nothing here writes persist or the RPMB.
set -eu

tgz=$1
d=/var/lib/wildos-fp
r=$d/android
mkdir -p $r
chmod 700 $d
tar xzf "$tgz" -C $r 2>/dev/null
mkdir -p $r/vendor/firmware_mnt/image $r/dev $r/proc $r/sys $r/data/vendor $r/mnt/vendor/persist

m=$(mktemp -d)
mount -o ro /dev/disk/by-partlabel/modem_a "$m"
for n in cmnlib cmnlib64 gfp9508 sl7000; do cp "$m"/image/$n.* $r/vendor/firmware_mnt/image/; done
umount "$m"
rmdir "$m"
q=/lib/firmware/updates/qcom/sdm845/oneplus6/qsee
mkdir -p $q
cp $r/vendor/firmware_mnt/image/* $q/

chown -R root:root $r
chmod -R go-w $r
modprobe wildos_qsee
ls -la /dev/qseecom /dev/ion /dev/goodix_fp
du -sh $r
