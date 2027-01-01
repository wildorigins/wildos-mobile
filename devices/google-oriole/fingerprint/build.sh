#!/usr/bin/env bash
# Builds the fingerprint bring-up tools as static arm64 binaries in the Wild
# OS build container, so they run on the phone whatever libc the image has.
#
#   devices/google-oriole/fingerprint/build.sh [out-dir]   (default: out/)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/out}
mkdir -p "$out"
docker run --rm -v "$here:/src:ro" -v "$out:/out" -u "$(id -u):$(id -g)" \
    wildos-mobile-build:dev bash -c '
        for t in tipc-probe wild-ssproxy fp-gpio; do
            aarch64-linux-gnu-gcc -O2 -Wall -Wextra -static -o /out/$t /src/$t.c || exit 1
        done'
ls -l "$out"
