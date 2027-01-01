#!/usr/bin/env bash
# Collects the two BCM4776 firmware files bcm4776-gnssd loads, from Google's
# factory image for the phone's own build:
#
#   SensorHub.patch          /vendor/firmware/SensorHub.patch, as is
#   gll-patch-4776_A0.bin    the ESW patch, cut out of /vendor/bin/hw/gpsd
#                            by nura's bcm4776-fwcut; nothing else of gpsd
#                            is kept, and gpsd is never run
#
#   devices/google-oriole/gps/firmware.sh <factory.zip> <out-dir>
#
# Install the result to /lib/firmware/brcm/bcm4776/ on the phone. Not
# redistributable, like firmware-wildos-oriole; this is meant to move into
# firmware/build.sh once GPS works. Needs python3, debugfs (e2fsprogs).
set -euo pipefail

zip=${1:?usage: firmware.sh <factory.zip> <out-dir>}
out=${2:?usage: firmware.sh <factory.zip> <out-dir>}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
. "$repo/kernel/gs101/kernel.conf"
tarball=${WILDOS_CACHE:-$repo/build/cache}/kernel-gs101/nura-$PATCHES_COMMIT.tar.gz
[ -s "$tarball" ] || { echo "$tarball missing: run gps/build.sh or the kernel build first" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fwcut=pixel6-mainline-nura-$PATCHES_COMMIT/main/bcm4776-gnssd/bcm4776-fwcut
tar -C "$work" -xzf "$tarball" "$fwcut"

python3 -I - "$zip" "$work/vendor.img" <<'EOF'
import shutil, sys, zipfile
outer = zipfile.ZipFile(sys.argv[1])
inner = [n for n in outer.namelist() if "/image-oriole-" in n][0]
with zipfile.ZipFile(outer.open(inner)) as z:
    with z.open("vendor.img") as i, open(sys.argv[2], "wb") as o:
        shutil.copyfileobj(i, o, 1 << 20)
EOF

# fwcut wants the vendor layout: VENDOR/firmware and VENDOR/bin/hw
mkdir -p "$work/v/firmware" "$work/v/bin/hw" "$out"
for f in firmware/SensorHub.patch bin/hw/gpsd; do
    debugfs -R "dump /$f $work/v/$f" "$work/vendor.img" 2>/dev/null
    [ -s "$work/v/$f" ] || { echo "/vendor/$f not found in vendor.img" >&2; exit 1; }
done
python3 -I "$work/$fwcut" "$work/v" "$out"
sha256sum "$out/SensorHub.patch" "$out/gll-patch-4776_A0.bin"
