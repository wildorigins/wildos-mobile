#!/usr/bin/env bash
# Builds the GNSS bring-up kit for the Pixel 6 as static arm64 binaries, so
# it runs on the phone whatever libc the image has:
#
#   bcm4776-gnssd   pixel6-mainline-nura's open (GPL-3.0) daemon for the
#                   BCM4776, from the same pinned commit our kernel's
#                   patches come from (kernel/gs101/kernel.conf)
#   nmea-cat        reads the NMEA socket and times the first fix
#   bcm4776-fwcut   nura's firmware collector (python3, run on the PC)
#   probe.sh        the on-phone checks and test run
#
#   devices/google-oriole/gps/build.sh [out-dir]   (default: out/)
#
# The daemon's source is checked against the sha512 its own APKBUILD pins,
# so a changed upstream tarball cannot slip in.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
out=${1:-$here/out}
. "$repo/kernel/gs101/kernel.conf"
cache=${WILDOS_CACHE:-$repo/build/cache}/kernel-gs101
tarball=$cache/nura-$PATCHES_COMMIT.tar.gz
mkdir -p "$out" "$cache"

if [ ! -s "$tarball" ]; then
    curl -fsSL -o "$tarball.part" \
        "https://github.com/TheNoswad/pixel6-mainline-nura/archive/$PATCHES_COMMIT.tar.gz"
    mv "$tarball.part" "$tarball"
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pkg=pixel6-mainline-nura-$PATCHES_COMMIT/main/bcm4776-gnssd
tar -C "$work" -xzf "$tarball" "$pkg"
src=$work/$pkg

(cd "$src" && sed -n '/^sha512sums="/,/^"/p' APKBUILD | grep -E '^[0-9a-f]{128}  ' | sha512sum -c --quiet) ||
    { echo "bcm4776-gnssd sources do not match their APKBUILD" >&2; exit 1; }

cp "$here/nmea-cat.c" "$src/"
docker run --rm -v "$src:/src:ro" -v "$out:/out" -u "$(id -u):$(id -g)" \
    wildos-mobile-build:dev bash -c '
        set -e
        cc="aarch64-linux-gnu-gcc -O2 -Wall -Wextra -Wno-unused-parameter -static"
        $cc -o /out/bcm4776-gnssd /src/bcm4776-gnssd.c -lm
        $cc -o /out/nmea-cat /src/nmea-cat.c'

install -m 755 "$src/bcm4776-fwcut" "$here/probe.sh" "$out/"
install -m 644 "$src/bcm4776-gnssd.service" "$src/bcm4776-gnssd.socket" \
    "$src/geoclue-bcm4776-gnssd.conf" "$src/README.md" "$out/"
mv "$out/README.md" "$out/bcm4776-gnssd.README.md"
ls -l "$out"
