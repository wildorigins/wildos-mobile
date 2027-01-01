#!/bin/sh
# GNSS probe for the Pixel 6 on Wild OS. Run as root from the kit directory
# gps/build.sh made (bcm4776-gnssd and nmea-cat next to this script).
#
#   sh probe.sh                 checks only; the chip stays in standby
#   sh probe.sh run [SECONDS]   checks, then one session (default 180 s):
#                               boot the chip, wait for a fix, log NMEA
#
# Everything goes to /root/gps-probe-<time>/ and a tarball of it. The run's
# NMEA and chip trace hold the phone's position: pull them to the PC for
# reading, never commit them.
#
# Firmware is looked for in ./fw, then /lib/firmware/brcm/bcm4776.
set -u

kit=$(cd "$(dirname "$0")" && pwd)
mode=${1:-check}
secs=${2:-180}
out=/root/gps-probe-$(date +%Y%m%d-%H%M%S)
mkdir -p "$out"
log=$out/probe.txt

# sha256 of the files gps/firmware.sh cut from CP3A.261005.002.A1, the
# build on this phone's slot a; SensorHub.patch also matches the hash in
# inventory/firmware/files.tsv
sh_sum=ba8fe38ffd9e9b20c7b679eea1d6315e3315a5dd66b00bd3f930b00d57d5ea55
gll_sum=ec0aa23ad8086c9301b4b5d846c7cd403bd34cbb99318b8e44268a0cf7c3f378

say() { echo "$*" | tee -a "$log"; }
run() { say "\$ $*"; sh -c "$*" >> "$log" 2>&1; echo >> "$log"; }

say "== kernel and modules"
run "uname -a"
run "lsmod | grep -E '^(bcm47765|bbd_pps_gpio|gnss)'"
run "modinfo -n bcm47765 bbd_pps_gpio"

say "== device nodes (ttyBCM carries SSI frames, bbd_control takes text commands)"
run "ls -l /dev/ttyBCM /dev/bbd_* /dev/gnss* 2>&1"

say "== SPI device and its nstandby attribute"
nstandby=
for d in /sys/bus/spi/devices/*; do
    drv=$(basename "$(readlink -f "$d/driver" 2>/dev/null)" 2>/dev/null)
    say "$(basename "$d"): modalias=$(cat "$d/modalias" 2>/dev/null) driver=$drv"
    if [ -e "$d/nstandby" ]; then
        nstandby=$d/nstandby
        say "  nstandby=$(cat "$nstandby" 2>/dev/null) ($nstandby)"
    fi
done
[ -n "$nstandby" ] || say "NO nstandby attribute: bcm47765 did not bind"
case $nstandby in
    */spi10.0/nstandby) ;;
    "") ;;
    *) say "nstandby is not on spi10.0: bcm4776-gnssd needs -n $nstandby" ;;
esac

say "== device tree: chip select as a GPIO (nura 0030) and the GNSS node"
run "find /proc/device-tree/ -name cs-gpios"
run "find /proc/device-tree/ -name 'bcm4775*'"
run "for p in \$(find /proc/device-tree/ -name 'bcm4775*'); do ls \$p; done"

say "== GNSS supplies (nura 0029 keeps ldo9s/10s/11s on)"
for r in /sys/class/regulator/regulator.*; do
    n=$(cat "$r/name" 2>/dev/null)
    case $n in
        *gnss*|*GNSS*)
            say "$n: state=$(cat "$r/state" 2>/dev/null) uV=$(cat "$r/microvolts" 2>/dev/null) users=$(cat "$r/num_users" 2>/dev/null)" ;;
    esac
done

say "== GPIOs, only if debugfs is already mounted (never mount it for this)"
[ -r /sys/kernel/debug/gpio ] && run "grep -iE 'gps|gnss|bbd|gpp10|nstandby|mcu|host' /sys/kernel/debug/gpio"

say "== firmware"
fw=
for d in "$kit/fw" /lib/firmware/brcm/bcm4776; do
    [ -s "$d/SensorHub.patch" ] && [ -s "$d/gll-patch-4776_A0.bin" ] && { fw=$d; break; }
done
if [ -n "$fw" ]; then
    say "using $fw"
    s1=$(sha256sum "$fw/SensorHub.patch" | cut -d' ' -f1)
    s2=$(sha256sum "$fw/gll-patch-4776_A0.bin" | cut -d' ' -f1)
    if [ "$s1" = "$sh_sum" ]; then say "SensorHub.patch: expected hash"; else say "SensorHub.patch: OTHER hash $s1"; fi
    if [ "$s2" = "$gll_sum" ]; then say "gll-patch-4776_A0.bin: expected hash"; else say "gll-patch-4776_A0.bin: OTHER hash $s2"; fi
else
    say "no firmware: run gps/firmware.sh on the PC and push fw/"
fi

say "== geoclue (needs 2.7 or later for [network-nmea] nmea-socket=)"
run "dpkg-query -W geoclue-2.0 libgeoclue-2-0 2>&1"
run "ls /etc/geoclue/conf.d/ && cat /etc/geoclue/conf.d/*.conf"
run "grep -n -A3 'network-nmea' /etc/geoclue/geoclue.conf"
run "systemctl is-active geoclue.service bcm4776-gnssd.socket bcm4776-gnssd.service 2>&1"
run "ls -l /run/gnss-share.sock 2>&1"
run "getent group geoclue"

say "== kernel log"
run "dmesg | grep -iE 'gps|gnss|bbd|bcm477|ssp|spi10' | tail -60"

if [ "$mode" = run ]; then
    say "== session test, $secs s"
    if [ -z "$fw" ] || [ -z "$nstandby" ] || [ ! -x "$kit/bcm4776-gnssd" ] || [ ! -x "$kit/nmea-cat" ]; then
        say "cannot run: needs firmware, the nstandby attribute and the kit binaries"
    else
        # A packaged daemon would hold the chip; the probe needs it to itself.
        systemctl stop bcm4776-gnssd.socket bcm4776-gnssd.service 2>/dev/null
        sock=/run/wild-gps-probe.sock
        dmesg -c > /dev/null 2>&1 || true
        "$kit/bcm4776-gnssd" -v -t "$out/chip-trace.jsonl" \
            -p "$fw/SensorHub.patch" -g "$fw/gll-patch-4776_A0.bin" \
            -n "$nstandby" -s "$sock" > "$out/gnssd.log" 2>&1 &
        pid=$!
        i=0
        while [ ! -S "$sock" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        say "daemon pid $pid; go outside or by a window now"
        "$kit/nmea-cat" "$sock" "$secs" > "$out/nmea.log" 2> "$out/nmea-summary.txt"
        say "nmea-cat exit $? (0 fix, 3 no fix, 1 no socket)"
        kill "$pid" 2>/dev/null
        # the daemon puts the chip back in standby on SIGTERM; give it time
        i=0
        while kill -0 "$pid" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        tee -a "$log" < "$out/nmea-summary.txt"
        say "-- daemon log (tail)"
        tail -40 "$out/gnssd.log" | tee -a "$log"
        dmesg > "$out/dmesg-run.txt" 2>&1
        say "nstandby after the run: $(cat "$nstandby" 2>/dev/null) (0 = standby)"
    fi
fi

tar -C "$(dirname "$out")" -czf "$out.tar.gz" "$(basename "$out")"
say "saved $out.tar.gz"
