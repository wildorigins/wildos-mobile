#!/usr/bin/env bash
# Builds the Pixel 6's two U-Boot boot images, one per A/B slot: M8's
# u-boot-gs101 (oriole branch) with wildify.py's Wild OS entry, wrapped as a
# header v4 boot image with an AVB footer (the stock bootloader will not
# start one without). Runs in the build container.
#
#   devices/google-oriole/u-boot/build.sh <avbtool.py> <out-dir>
#
# Output: u-boot-a.img (for boot_a, loads wboot_a) and u-boot-b.img.
set -euo pipefail

avbtool=$(realpath "${1:?usage: build.sh <avbtool.py> <out-dir>}")
out=$(realpath -m "${2:?usage: build.sh <avbtool.py> <out-dir>}")
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
# The commit M8's own prebuilt oriole-uboot-boot.img came from, plus the
# prebuilt's commit on top (which only adds that binary).
UBOOT_COMMIT=fe61baf8
cache=${WILDOS_CACHE:-$repo/build/cache}/u-boot-gs101

need="clang lld llvm python3 python3-cairo bison flex bc libssl-dev libgnutls28-dev uuid-dev git"
missing=$(for p in $need; do dpkg -s "$p" >/dev/null 2>&1 || echo "$p"; done)
if [ -n "$missing" ]; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends $missing >/dev/null
fi

# The cache sits on the host's checkout, owned by another user than the
# container's root.
git config --global --add safe.directory "$cache"
if [ ! -d "$cache/.git" ]; then
    git clone -q -b oriole https://github.com/m8l8th814n-eng/u-boot-gs101.git "$cache"
fi
git -C "$cache" fetch -q origin oriole
git -C "$cache" worktree prune
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$cache" worktree add -q --detach "$work/src" "$UBOOT_COMMIT"
cd "$work/src"
python3 "$here/wildify.py"

# LLVM through the shims M8's build.sh sets up.
shims=$work/shims
mkdir -p "$shims"
printf '#!/bin/sh\nexec clang --target=aarch64-linux-gnu "$@" -fintegrated-as\n' > "$shims/aarch64-linux-gnu-gcc"
for t in ar nm strip objcopy objdump ranlib readelf; do
    printf '#!/bin/sh\nexec llvm-%s "$@"\n' "$t" > "$shims/aarch64-linux-gnu-$t"
done
printf '#!/bin/sh\nexec ld.lld "$@"\n' > "$shims/aarch64-linux-gnu-ld"
cp "$shims/aarch64-linux-gnu-ld" "$shims/aarch64-linux-gnu-ld.bfd"
chmod +x "$shims"/*
export PATH="$shims:$PATH"

mkdir -p "$out"
for slot in a b; do
    part=1; [ "$slot" = b ] && part=2
    make -s mrproper
    make -s oriole_defconfig
    # The slot goes in the header, not KCFLAGS: extra flags there change
    # how clang folds constants and break dwc3's compile-time asserts.
    sed -i "s/^#define WILD_SLOT_PART .*/#define WILD_SLOT_PART $part/" include/configs/oriole.h
    make -s CROSS_COMPILE=aarch64-linux-gnu- -j"$(nproc)"
    python3 board/google/oriole/mkbootimg.py u-boot.bin "$out/u-boot-$slot.img"
    python3 "$avbtool" add_hash_footer --image "$out/u-boot-$slot.img" \
        --partition_name boot --partition_size 67108864
done
git -C "$cache" worktree remove --force "$work/src"
ls -la "$out"/u-boot-*.img
