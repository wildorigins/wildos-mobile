#!/bin/sh
# Runs tests/updates/rauc-stream-test.py in a privileged build container:
#   tests/updates/rauc-stream-test.sh OLD_DIR TARGET_DIR NEW_DIR [KEYRING]
# The release directories are build/DEVICE/release/VERSION; KEYRING is the
# update CA the bundles are signed under (build/release-keys/update-ca.pem).
set -eu
REPO=$(cd "$(dirname "$0")/../.." && pwd)
abs() { (cd "$1" && pwd); }
OLD=$(abs "$1"); TARGET=$(abs "$2"); NEW=$(abs "$3")
KEYRING=$(realpath "${4:-$REPO/build/release-keys/update-ca.pem}")
BUNDLE=$(basename "$(ls "$NEW"/*.raucb)")
exec docker run --rm --privileged -v /lib/modules:/lib/modules:ro -v /dev:/dev \
    -v "$REPO":/repo:ro -v "$OLD":/old:ro -v "$TARGET":/target:ro -v "$NEW":/new:ro \
    -v "$KEYRING":/keyring.pem:ro \
    wildos-mobile-build:dev nice -n 19 python3 /repo/tests/updates/rauc-stream-test.py \
    --serve "/new/$BUNDLE" --old-system /old/system.img --old-boot /old/boot.img \
    --target-system /target/system.img --target-boot /target/boot.img \
    --expect-system /new/system.img --expect-boot /new/boot.img --keyring /keyring.pem --slot-size 1200
