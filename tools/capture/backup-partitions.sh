#!/usr/bin/env bash
# Copies every partition of a rooted Android phone that a factory image cannot
# put back: calibration, IMEI and radio state (efs, persist, modem_userdata,
# devinfo, mfg_data), plus the boot chain and the whole bootloader LUNs, so a
# bad flash can always be undone. Skips super and userdata, which the factory
# image recreates.
#
#   tools/capture/backup-partitions.sh <out-dir> [adb serial]
set -euo pipefail

out=${1:?usage: backup-partitions.sh <out-dir> [adb serial]}
adb=${ADB:-adb}
[[ -n ${2:-} ]] && adb="$adb -s $2"
export MSYS_NO_PATHCONV=1

$adb shell 'su -c id' | grep -q 'uid=0' || { echo "needs root over adb" >&2; exit 1; }
mkdir -p "$out"

# Pixels also list each whole LUN (sda, sdb...) by name; the small boot LUNs
# are worth keeping whole, the main one is the 128 GB disk itself.
parts=$($adb shell 'su -c "ls /dev/block/by-name"' | tr -d '\r' | grep -vxE 'super|userdata|sda')
for p in $parts; do
  # Resumable: a part already copied and checked is not read again.
  grep -q " $p.img\$" "$out/SHA256SUMS" 2>/dev/null && continue
  $adb exec-out "su -c 'dd if=/dev/block/by-name/$p bs=1M 2>/dev/null'" > "$out/$p.img"
  want=$($adb shell "su -c 'sha256sum /dev/block/by-name/$p'" | cut -d' ' -f1)
  got=$(sha256sum "$out/$p.img" | cut -d' ' -f1)
  [[ $want == "$got" ]] || { echo "MISMATCH $p" >&2; exit 1; }
  printf '%s  %s.img\n' "$got" "$p" >> "$out/SHA256SUMS"
  echo "ok $p $(stat -c %s "$out/$p.img")"
done
