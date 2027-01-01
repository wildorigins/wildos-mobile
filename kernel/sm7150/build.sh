#!/usr/bin/env bash
# Builds the sm7150 (Samsung Galaxy A71) kernel and firmware as Debian
# packages: the sm7150-mainline tree at the pin in kernel.conf (the
# same source postmarketOS's linux-postmarketos-qcom-sm7150 builds),
# the tree's own defconfig + sm7150.config as the base configuration,
# then Wild OS's fragments (kernel/wildos-base.config, then
# wildos-sm7150.config) on top, and any patches in patches-wildos/
# (0001 carries the Galaxy A71 device tree from sm7150-mainline/linux
# PR #44, which the pinned tree does not have yet).
# Modelled on kernel/msm8996/build.sh, which see for the packaging
# pattern. Runs inside the build container:
#
#   docker run --rm -v REPO:/src -w /src wildos-mobile-build:dev kernel/sm7150/build.sh
#
# Output in build/kernel/sm7150/: the linux-image and firmware .debs,
# Image.gz (what the stock bootloader takes, with the device tree
# appended by the device's export-boot.sh), the A71 device tree and
# kernelrelease.
#
# STATUS: written for the port's Stage 1; not yet run end to end. The
# config fragments and the A71 device tree were validated against the
# pinned tree itself on 2027-01-02 (config merge + fragment check,
# DTB compile, targeted module builds — see
# devices/samsung-a71/README.md, "Validation state").
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
. "$here/kernel.conf"
out=$repo/build/kernel/sm7150
cache=${WILDOS_CACHE:-$repo/build/cache}/kernel-sm7150
work=/tmp/sm7150-work
jobs=${WILDOS_KERNEL_JOBS:-$(nproc)}
mkdir -p "$out" "$cache"

need="flex bison bc libssl-dev libelf-dev rsync kmod cpio python3 dwarves clang lld llvm"
missing=$(for p in $need; do dpkg -s "$p" >/dev/null 2>&1 || echo "$p"; done)
if [ -n "$missing" ]; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends $missing >/dev/null
fi

fetch() { # url file sha512
    if [ ! -s "$cache/$2" ]; then
        curl -fsSL -o "$cache/$2.part" "$1" && mv "$cache/$2.part" "$cache/$2"
    fi
    echo "$3  $cache/$2" | sha512sum -c --quiet - || { echo "hash mismatch: $2" >&2; exit 1; }
}
fetch "$KERNEL_TARBALL_URL" "$KERNEL_TARBALL" "$KERNEL_TARBALL_SHA512"

rm -rf "$work" && mkdir -p "$work"
tar -C "$work" -xzf "$cache/$KERNEL_TARBALL"
src=$work/linux-$KERNEL_COMMIT
cd "$src"
for p in "$here"/patches-wildos/*.patch; do
    [ -e "$p" ] || continue
    case $p in *.wip) continue ;; esac
    patch -p1 -s -N < "$p" || { echo "patch failed: patches-wildos/${p##*/}" >&2; exit 1; }
done

K="make ARCH=arm64 LLVM=1 -j$jobs"
$K defconfig >/dev/null
# Fragments in order: the tree's SM7150 fragment, the SoC-agnostic
# policy, then this family's pins.
scripts/kconfig/merge_config.sh -m .config \
    "$src/arch/arm64/configs/sm7150.config" \
    "$repo/kernel/wildos-base.config" "$here/wildos-sm7150.config" >/dev/null
$K olddefconfig >/dev/null
# olddefconfig drops a symbol whose dependencies are missing without a
# word; check every one the Wild OS fragments asked for (as
# tools/kernel.sh and the gs101 build do). The tree's own
# sm7150.config is NOT checked: Wild OS deliberately overrides some
# of it (DRM_MSM=m, ATH10K=m — see wildos-sm7150.config), and it
# carries dead lines of its own (CONFIG_TOUCHSCREEN_ST_FTS_V521
# names no symbol in this tree).
bad=0
while IFS= read -r line; do
    line=${line#"${line%%[![:space:]]*}"}
    case $line in
        CONFIG_*=n) grep -qx "# ${line%=n} is not set" .config || { echo "dropped: $line" >&2; bad=1; } ;;
        CONFIG_*=*) grep -qx "$line" .config || { echo "dropped: $line" >&2; bad=1; } ;;
    esac
done < <(cat "$repo/kernel/wildos-base.config" "$here/wildos-sm7150.config")
[ "$bad" = 0 ] || { echo "sm7150 build: options above did not take" >&2; exit 1; }

export KBUILD_BUILD_USER=wildos KBUILD_BUILD_HOST=wildos KBUILD_BUILD_VERSION=1
log=$out/build.log
$K Image.gz dtbs modules > "$log" 2>&1 || { tail -40 "$log"; exit 1; }

rel=$($K -s kernelrelease)
stage=$work/stage
mkdir -p "$stage/DEBIAN" "$stage/usr/lib/linux-image-$rel" "$stage/boot"
$K INSTALL_MOD_PATH="$stage/usr" INSTALL_MOD_STRIP=1 modules_install >> "$log" 2>&1
rm -f "$stage/usr/lib/modules/$rel/build" "$stage/usr/lib/modules/$rel/source"
depmod -b "$stage/usr" "$rel"
cp arch/arm64/boot/Image.gz "$stage/boot/vmlinuz-$rel"
cp .config "$stage/boot/config-$rel"
cp arch/arm64/boot/dts/qcom/sm7150-samsung-a715f.dtb "$stage/usr/lib/linux-image-$rel/"
for step in postinst postrm; do
    cat > "$stage/DEBIAN/$step" <<EOF
#!/bin/sh
set -e
[ -d /etc/kernel/$step.d ] && run-parts --report --exit-on-error --arg="$rel" --arg="/boot/vmlinuz-$rel" /etc/kernel/$step.d
exit 0
EOF
    chmod 755 "$stage/DEBIAN/$step"
done
cat > "$stage/DEBIAN/control" <<EOF
Package: linux-image-$rel
Version: $KERNEL_DEBVERSION
Architecture: arm64
Maintainer: Wild OS <dev@wildos.invalid>
Section: kernel
Priority: optional
Provides: linux-image, wildos-kernel-sm7150
Description: Linux $rel for Qualcomm sm7150 (Samsung Galaxy A71)
 The sm7150-mainline tree at the kernel.conf pin, with the tree's
 defconfig + sm7150.config and Wild OS's options.
EOF
dpkg-deb --root-owner-group -Zxz -b "$stage" "$out/linux-image-${rel}_${KERNEL_DEBVERSION}_arm64.deb" >/dev/null

# The firmware package: the unsigned blobs in firmware.list from
# linux-firmware at the tag in firmware.conf. The device-signed blobs
# are NOT packaged: droid-juicer copies them from the phone's own
# partitions at first boot (the fajita pattern).
. "$here/firmware.conf"
fstage=$work/fstage
mkdir -p "$fstage/DEBIAN" "$fstage/usr/lib/firmware"
while read -r hash path; do
    case $hash in ''|\#*) continue ;; esac
    [ "$hash" != TODO ] || { echo "firmware.list: $path has no hash yet (see the file)" >&2; exit 1; }
    curl -fsSL -o "$cache/fw-${path##*/}" \
        "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/$path?h=$LINUX_FIRMWARE_TAG"
    echo "$hash  $cache/fw-${path##*/}" | sha256sum -c --quiet - \
        || { echo "firmware.list: hash mismatch for $path" >&2; exit 1; }
    install -Dm644 "$cache/fw-${path##*/}" "$fstage/usr/lib/firmware/$path"
done < "$here/firmware.list"
cat > "$fstage/DEBIAN/control" <<EOF
Package: $FIRMWARE_PACKAGE
Version: $LINUX_FIRMWARE_TAG-$FIRMWARE_REVISION
Architecture: arm64
Maintainer: Wild OS <dev@wildos.invalid>
Section: kernel
Priority: optional
Provides: wildos-firmware-sm7150
Description: Firmware for Qualcomm sm7150 (Samsung Galaxy A71)
 The unsigned blobs in firmware.list from linux-firmware. The
 device-signed blobs come from the phone's own partitions at first
 boot (droid-juicer).
EOF
dpkg-deb --root-owner-group -Zxz -b "$fstage" "$out/${FIRMWARE_PACKAGE}_${LINUX_FIRMWARE_TAG}-${FIRMWARE_REVISION}_arm64.deb" >/dev/null

rm -f "$out"/*.deb.old
cp arch/arm64/boot/Image.gz "$out/"
cp arch/arm64/boot/dts/qcom/sm7150-samsung-a715f.dtb "$out/"
echo "$rel" > "$out/kernelrelease"
ls -la "$out"
