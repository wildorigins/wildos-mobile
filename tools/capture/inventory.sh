#!/usr/bin/env bash
# Hardware inventory of a rooted Android phone, for porting its drivers to
# mainline. Read only: nothing on the phone is written outside /data/local/tmp,
# apart from mounting debugfs, which goes away on reboot.
#
#   tools/capture/inventory.sh <out-dir> [adb serial]
#
# Firmware files are listed with their hashes, never copied: they are the
# vendor's, and users fetch them from their own phone.
set -euo pipefail

out=${1:?usage: inventory.sh <out-dir> [adb serial]}
adb=${ADB:-adb}
[[ -n ${2:-} ]] && adb="$adb -s $2"
# Git Bash rewrites /data/... arguments into Windows paths otherwise.
export MSYS_NO_PATHCONV=1

tmp=/data/local/tmp/wild-inventory

$adb shell 'su -c id' | grep -q 'uid=0' || { echo "needs root over adb (Magisk: grant Shell)" >&2; exit 1; }

# Individual sources are missing on some phones, so the phone-side script's
# exit status means nothing; its last line says whether it got to the end.
$adb shell "su -c 'sh -s'" <<EOF | tee /dev/stderr | grep -q CAPTURED || { echo "capture did not finish" >&2; exit 1; }
set -u
T=$tmp
rm -rf \$T; mkdir -p \$T/system \$T/kernel \$T/devices \$T/power \$T/firmware \$T/init \$T/selinux \$T/hal \$T/storage
mountpoint -q /sys/kernel/debug || mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null

getprop > \$T/system/getprop.txt
cat /proc/version > \$T/kernel/version.txt
cat /proc/cmdline > \$T/kernel/cmdline.txt
cat /proc/bootconfig > \$T/kernel/bootconfig.txt 2>/dev/null
cat /proc/cpuinfo > \$T/system/cpuinfo.txt
cat /proc/meminfo > \$T/system/meminfo.txt
cat /proc/iomem > \$T/kernel/iomem.txt
cat /proc/interrupts > \$T/kernel/interrupts.txt
cat /proc/modules > \$T/kernel/modules-loaded.txt
dmesg > \$T/kernel/dmesg.txt
zcat /proc/config.gz > \$T/kernel/config.txt 2>/dev/null
pm list packages -f > \$T/system/packages.txt

cp /sys/firmware/fdt \$T/kernel/fdt.dtb
# One line per node that binds a driver: path, compatible, reg, status.
# /proc/device-tree is a symlink, which find will not descend into.
DT=/sys/firmware/devicetree/base
find \$DT -name compatible | sort | while read c; do
  d=\${c%/compatible}
  printf '%s\t%s' "\${d#\$DT}" "\$(tr '\0' ' ' < \$c)"
  [ -f \$d/reg ] && printf '\treg=%s' "\$(od -An -tx4 -v \$d/reg | tr -s ' \n' ' ')"
  [ -f \$d/status ] && printf '\tstatus=%s' "\$(tr -d '\0' < \$d/status)"
  echo
done > \$T/devices/devicetree-nodes.tsv

# Every device on every bus, and which driver (if any) claimed it.
for b in /sys/bus/*; do
  for d in \$b/devices/*; do
    [ -e "\$d" ] || continue
    drv=\$(readlink "\$d/driver" 2>/dev/null); drv=\${drv##*/}
    of=; [ -f "\$d/of_node/compatible" ] && of=\$(tr '\0' ' ' < "\$d/of_node/compatible")
    printf '%s\t%s\t%s\t%s\n' "\${b##*/}" "\${d##*/}" "\${drv:--}" "\${of:--}"
  done
done > \$T/devices/bus-devices.tsv

for m in \$(find /vendor/lib/modules /vendor_dlkm/lib/modules /system/lib/modules /lib/modules -name '*.ko' 2>/dev/null | sort); do
  echo "== \$m"; modinfo \$m 2>/dev/null | grep -E '^(description|author|license|firmware|alias|depends|parm):'
done > \$T/kernel/modinfo.txt

cat /proc/bus/input/devices > \$T/devices/input.txt
cat /proc/asound/cards /proc/asound/pcm > \$T/devices/sound.txt 2>/dev/null
ls -la /dev /dev/block/by-name 2>/dev/null > \$T/storage/dev.txt
ls -la /dev/block/platform/*/by-name 2>/dev/null >> \$T/storage/dev.txt
cat /proc/partitions > \$T/storage/partitions.txt

D=/sys/kernel/debug
# Not clk_summary: on Tensor (gs101) it recalculates rates by reading clock
# registers inside power-gated blocks, which panics the kernel with an
# asynchronous SError. The enable and prepare counts are plain counters.
for c in \$D/clk/*/clk_enable_count; do
  d=\${c%/clk_enable_count}
  printf '%s\t%s\t%s\n' "\${d##*/}" "\$(cat \$c)" "\$(cat \$d/clk_prepare_count 2>/dev/null)"
done > \$T/power/clk_counts.tsv 2>/dev/null
[ -f \$D/gpio ] && cat \$D/gpio > \$T/power/gpio.txt
[ -d \$D/pinctrl ] && for p in \$D/pinctrl/*/pinmux-pins; do echo "== \$p"; cat \$p; done > \$T/power/pinmux.txt 2>/dev/null
for r in /sys/class/regulator/*; do
  printf '%s\t%s\t%s\t%s\n' "\${r##*/}" "\$(cat \$r/name 2>/dev/null)" "\$(cat \$r/microvolts 2>/dev/null)" "\$(cat \$r/state 2>/dev/null)"
done > \$T/power/regulators.tsv
for p in /sys/class/power_supply/*; do echo "== \${p##*/}"; cat \$p/uevent 2>/dev/null; done > \$T/power/power_supply.txt
for z in /sys/class/thermal/thermal_zone*; do
  printf '%s\t%s\t%s\n' "\${z##*/}" "\$(cat \$z/type)" "\$(cat \$z/temp 2>/dev/null)"
done > \$T/power/thermal.tsv
for c in /sys/devices/system/cpu/cpufreq/policy*; do
  echo "== \${c##*/} cpus=\$(cat \$c/related_cpus) governor=\$(cat \$c/scaling_governor)"
  cat \$c/scaling_available_frequencies 2>/dev/null
done > \$T/power/cpufreq.txt

find /vendor/firmware /vendor/firmware_mnt /lib/firmware /odm/firmware -type f 2>/dev/null | sort | while read f; do
  printf '%s\t%s\t%s\n' "\$(sha256sum \$f | cut -d' ' -f1)" "\$(stat -c %s \$f)" "\$f"
done > \$T/firmware/files.tsv

cp -r /vendor/etc/init \$T/init/vendor 2>/dev/null
cp -r /system/etc/init \$T/init/system 2>/dev/null
cp /*.rc /vendor/etc/init/hw/*.rc /vendor/ueventd.rc /system/etc/ueventd.rc \$T/init/ 2>/dev/null
cp -r /vendor/etc/selinux \$T/selinux/vendor
cp -r /system/etc/selinux \$T/selinux/system
cp /sys/fs/selinux/policy \$T/selinux/policy.bin

lshal > \$T/hal/lshal.txt 2>&1
service list > \$T/hal/services.txt 2>&1
cp -r /vendor/etc/vintf \$T/hal/vintf-vendor 2>/dev/null
cp -r /system/etc/vintf \$T/hal/vintf-system 2>/dev/null
ls -la /vendor/bin /vendor/bin/hw /vendor/lib64 /vendor/lib64/hw > \$T/hal/vendor-binaries.txt 2>/dev/null

# Unique per-phone identifiers have no porting value; keep them out of the repo.
sn=\$(getprop ro.serialno)
[ -n "\$sn" ] && grep -rlI -e "\$sn" -e 'soc.id' \$T | while read f; do
  sed -i -e "s/\$sn/SERIAL/g" -e 's/\(hw.soc.id = \)"[0-9a-f]*"/\1"SOCID"/' \$f
done

chmod -R a+rX \$T
echo CAPTURED
EOF

mkdir -p "$out"
$adb pull "$tmp/." "$out" >/dev/null
$adb shell "su -c 'rm -rf $tmp'"
echo "inventory in $out"
