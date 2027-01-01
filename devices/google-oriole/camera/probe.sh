#!/usr/bin/env bash
# Camera probe for the Pixel 6 (oriole). Run on the phone as root:
#
#   sudo bash probe.sh [--with-gn1]
#
# Collects everything needed to say where the camera breaks, from the CSIS
# capture nodes up to what Qt Multimedia (and so wild-camera) sees, into
# /tmp/camprobe-<time>/ and a tarball next to it. Nothing is changed on the
# phone apart from module parameters it only reads.
#
# The GN1 main sensor is left out of the raw stream test unless --with-gn1 is
# given: its C-PHY link is known to give CSIS frame errors and all-zero
# buffers, and the receivers share one WDMA routing slot, so a stuck GN1
# stream could spoil the tests that follow it.
set -u

with_gn1=0
[ "${1:-}" = "--with-gn1" ] && with_gn1=1

out=/tmp/camprobe-$(date +%Y%m%d-%H%M%S)
mkdir -p "$out"
log() { printf '%s\n' "$*" | tee -a "$out/summary.txt"; }
have() { command -v "$1" >/dev/null 2>&1; }
run() {
    local name=$1; shift
    { echo "\$ $*"; timeout 30 "$@" 2>&1; echo "exit $?"; } >"$out/$name.txt"
}

log "camera probe $(date -Is) on $(uname -r)"

# Missing tools are reported instead of installed, so the probe never needs
# the network and never changes the image.
for t in v4l2-ctl media-ctl cam libcamerify gst-launch-1.0 gst-device-monitor-1.0; do
    have "$t" || log "missing: $t"
done
have v4l2-ctl || log "  v4l2-ctl and media-ctl come from v4l-utils"

dpkg -l 'libcamera*' 'gstreamer1.0-libcamera' 'libqt6multimedia6*' 'qml6-module-qtmultimedia' \
    'v4l-utils' 'wild-camera' 2>/dev/null | grep '^ii' >"$out/packages.txt"
qtplug=$(ls -d /usr/lib/*/qt6/plugins/multimedia 2>/dev/null | head -1)
ls -l "$qtplug" >"$out/qt-multimedia-plugins.txt" 2>&1
log "Qt multimedia backends: $(ls "$qtplug" 2>/dev/null | tr '\n' ' ')"

lsmod | grep -E 'gs101|csis|imx355|imx386|s5kgn1|lm3644|system_heap' >"$out/modules.txt"
for p in /sys/module/gs101_mipi_csis/parameters/*; do
    [ -r "$p" ] && echo "${p##*/}=$(cat "$p")"
done >"$out/csis-params.txt"
ls -l /dev/video* /dev/media* /dev/v4l-subdev* /dev/dma_heap/ >"$out/devnodes.txt" 2>&1
cat /proc/cmdline >"$out/cmdline.txt"
cat /etc/modprobe.d/*.conf 2>/dev/null | grep -i -E 's5kgn1|imx|csis' >"$out/modprobe.txt"
dmesg >"$out/dmesg-before.txt"
grep -i -E 'csis|imx355|imx386|s5kgn1|lm3644|camera' "$out/dmesg-before.txt" >"$out/dmesg-camera.txt"

# Which sensor each capture node belongs to: the CSIS driver names its video
# node "gs101-csis <sensor>".
log ""
log "capture nodes:"
for v in /sys/class/video4linux/video*; do
    [ -e "$v/name" ] || continue
    log "  /dev/${v##*/}: $(cat "$v/name") ($(basename "$(readlink -f "$v/device")"))"
done

for m in /dev/media*; do
    [ -e "$m" ] || continue
    have media-ctl && run "media-${m##*/}" media-ctl -d "$m" -p
done
for v in /dev/video*; do
    have v4l2-ctl || break
    run "v4l2-${v##*/}-all" v4l2-ctl -d "$v" --all
    run "v4l2-${v##*/}-formats" v4l2-ctl -d "$v" --list-formats-ext
done
# Exposure, gain and blanking must be on the sensor subdevs for libcamera's
# AGC to work at all.
for s in /dev/v4l-subdev*; do
    have v4l2-ctl || break
    run "subdev-${s##*/}" v4l2-ctl -d "$s" --all --list-ctrls
done

# Raw Bayer straight from each receiver, no ISP. One node at a time, since
# only one CSIS link can feed the WDMA at once. 1640x1232 is a mode both
# Sony sensors have; the CSIS driver pushes the size to the sensor itself.
log ""
log "raw V4L2 streams:"
for v in /sys/class/video4linux/video*; do
    have v4l2-ctl || break
    n=/dev/${v##*/}
    name=$(cat "$v/name" 2>/dev/null)
    case $name in
        *s5kgn1*) [ "$with_gn1" = 1 ] || { log "  $n ($name): skipped, pass --with-gn1"; continue; } ;;
    esac
    raw=$out/raw-${v##*/}.bin
    dmesg -C 2>/dev/null
    timeout 20 v4l2-ctl -d "$n" --set-fmt-video=width=1640,height=1232,pixelformat=RG10 \
        --stream-mmap=4 --stream-count=8 --stream-to="$raw" --verbose \
        >"$out/raw-${v##*/}.txt" 2>&1
    rc=$?
    dmesg >"$out/raw-${v##*/}-dmesg.txt"
    bytes=$(stat -c %s "$raw" 2>/dev/null || echo 0)
    # All-zero buffers are how a dead link shows up (the GN1 does this), so
    # count the non-zero bytes rather than trust the frame count.
    nonzero=$(head -c 4000000 "$raw" 2>/dev/null | tr -d '\000' | wc -c)
    log "  $n ($name): exit $rc, $bytes bytes, $nonzero non-zero in the first 4 MB"
    # Keep one frame only: the rest is just space on the phone.
    [ -s "$raw" ] && head -c $((1640 * 1232 * 2)) "$raw" >"$raw.1" && mv "$raw.1" "$raw"
done

# libcamera: what the simple pipeline finds, then a capture per camera
# through the software ISP. BGR888 so cam can write a viewable PPM. cam
# takes -C and -F values only when attached: "-C 30" is a usage error.
if have cam; then
    log ""
    LIBCAMERA_LOG_LEVELS='*:DEBUG' cam -l >"$out/cam-list.txt" 2>"$out/cam-list-debug.txt"
    sed -n '/Available cameras/,$p' "$out/cam-list.txt" | tee -a "$out/summary.txt"
    ncam=$(grep -c -E '^[0-9]+:' "$out/cam-list.txt")
    for i in $(seq 1 "$ncam"); do
        line=$(grep -E "^$i:" "$out/cam-list.txt")
        case $line in
            *s5kgn1*) [ "$with_gn1" = 1 ] || { log "  cam $i: skipped GN1"; continue; } ;;
        esac
        LIBCAMERA_LOG_LEVELS='*:INFO,SoftwareIsp:DEBUG,Debayer:DEBUG,SimplePipeline:DEBUG' \
            timeout 30 cam -c "$i" -C30 -s role=viewfinder,pixelformat=BGR888 \
            -F"$out/cam$i-#.ppm" >"$out/cam$i.txt" 2>&1
        rc=$?
        # cam prints one line per completed request with its timestamp;
        # their spacing gives the real frame rate.
        frames=$(grep -c -E '^[0-9]+\.[0-9]+ ' "$out/cam$i.txt")
        log "  cam $i: exit $rc, $frames frames"
        ls "$out"/cam"$i"-*.ppm 2>/dev/null | head -n -2 | xargs -r rm -f
    done
fi

# What Qt Multimedia's FFmpeg backend sees. It lists a /dev/video* node only
# when at least one of its formats is in Qt's V4L2 table (YUV, RGB, NV12,
# MJPEG), so raw Bayer nodes are dropped and wild-camera finds no camera.
# Through libcamerify the same nodes are served by libcamera, with the
# software ISP's RGB formats.
if have v4l2-ctl && have libcamerify; then
    for v in /dev/video*; do
        run "libcamerify-${v##*/}-formats" libcamerify v4l2-ctl -d "$v" --list-formats-ext
    done
    log ""
    log "formats under libcamerify (what Qt would get):"
    grep -h -E "^\s*\[[0-9]+\]" "$out"/libcamerify-video*-formats.txt | sort -u | sed 's/^/  /' |
        tee -a "$out/summary.txt" >/dev/null
fi

# The GStreamer route: libcamerasrc, and whether the device monitor offers
# the cameras the way Qt's GStreamer backend would look for them.
if have gst-device-monitor-1.0; then
    run gst-device-monitor gst-device-monitor-1.0 Video/Source
fi
if have gst-launch-1.0; then
    run gst-libcamerasrc gst-launch-1.0 -v libcamerasrc num-buffers=30 ! \
        video/x-raw,width=1280,height=720 ! fakesink
    log "gst libcamerasrc: $(tail -1 "$out/gst-libcamerasrc.txt")"
fi

dmesg >"$out/dmesg-after.txt"
tar -C /tmp -czf "$out.tar.gz" "${out##*/}"
log ""
log "results: $out.tar.gz"
