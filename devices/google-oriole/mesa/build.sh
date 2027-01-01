#!/usr/bin/env bash
# Builds the Pixel 6's Mesa: Debian trixie's 25.0.7-2+deb13u1 with
# gs101-g78.patch, cut to this phone's drivers (debian/rules here), as
# 25.0.7-2+deb13u1+wildos1. The packages go to the Pixel's own package
# folder only, never to other phones' images.
#
#   devices/google-oriole/mesa/build.sh [DEBS_DIR]   (default: build/oriole/debs/arm64)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
debs=$(realpath -m "${1:-$repo/build/oriole/debs/arm64}")
cache="$repo/build/cache"
mkdir -p "$debs" "$cache"

pool=https://deb.debian.org/debian/pool/main/m/mesa
fetch() {
    local name=$1 sha=$2
    if [ ! -f "$cache/$name" ]; then
        curl -fsSL -o "$cache/$name.part" "$pool/$name"
        mv "$cache/$name.part" "$cache/$name"
    fi
    echo "$sha  $cache/$name" | sha256sum -c --quiet -
}
fetch mesa_25.0.7.orig.tar.xz 592272df3cf01e85e7db300c449df5061092574d099da275d19e97ef0510f8a6
fetch mesa_25.0.7-2+deb13u1.debian.tar.xz 7ea51db6f4c6a39d28269975b7f652e37333a283819557c5901cbd3eccee446a

docker run --rm -v "$here:/pkg:ro" -v "$cache:/cache:ro" -v "$debs:/out" \
    -e DEB_BUILD_OPTIONS="noautodbgsym nocheck parallel=${WILDOS_JOBS:-12}" \
    wildos-mobile-build:dev bash -euo pipefail -c '
        apt-get update -qq
        apt-get install -y -q --no-install-recommends \
            glslang-tools python3-mako python3-ply python3-pycparser \
            python3-setuptools flex bison wayland-protocols libwayland-bin qemu-user \
            libdrm-dev:arm64 libx11-dev:arm64 libxxf86vm-dev:arm64 libexpat1-dev:arm64 \
            libxfixes-dev:arm64 libxext-dev:arm64 libvulkan-dev:arm64 libx11-xcb-dev:arm64 \
            libxcb-dri2-0-dev:arm64 libxcb-glx0-dev:arm64 libxcb-xfixes0-dev:arm64 \
            libxcb-dri3-dev:arm64 libxcb-present-dev:arm64 libxcb-randr0-dev:arm64 \
            libxcb-shm0-dev:arm64 libxcb-sync-dev:arm64 libxrandr-dev:arm64 \
            libxshmfence-dev:arm64 libzstd-dev:arm64 libelf-dev:arm64 libwayland-dev:arm64 \
            libwayland-egl-backend-dev:arm64 libllvm19:arm64 libz3-dev:arm64 zlib1g-dev:arm64 \
            libxml2-dev:arm64 libffi-dev:arm64 libncurses-dev:arm64 \
            libglvnd-core-dev:arm64 pkgconf:arm64 > /tmp/deps.log 2>&1 || { tail -30 /tmp/deps.log; exit 1; }
        # arm64 llvm-19-dev without the arm64 Python its tools want, which
        # cannot sit beside the native one: headers, libraries and
        # llvm-config are all the build reads.
        mkdir -p /tmp/llvm && cd /tmp/llvm
        apt-get download -q llvm-19-dev:arm64 llvm-19:arm64 llvm-19-runtime:arm64 >/dev/null
        dpkg --force-depends -i ./*.deb > /tmp/llvm.log 2>&1 || { tail -30 /tmp/llvm.log; exit 1; }
        mkdir -p /work/mesa && cd /work/mesa
        tar -xJf /cache/mesa_25.0.7.orig.tar.xz --strip-components=1
        tar -xJf /cache/mesa_25.0.7-2+deb13u1.debian.tar.xz
        # Debian patches first, then ours.
        cp /pkg/gs101-g78.patch debian/patches/
        echo gs101-g78.patch >> debian/patches/series
        while read -r p; do
            case "$p" in ""|\#*) continue ;; esac
            patch -p1 --no-backup-if-mismatch -s < "debian/patches/$p"
        done < debian/patches/series
        cp /pkg/debian/control /pkg/debian/rules /pkg/debian/mesa-vulkan-drivers.install debian/
        cat /pkg/debian/changelog.wildos debian/changelog > /tmp/changelog
        mv /tmp/changelog debian/changelog
        dpkg-buildpackage -a arm64 -B -d -us -uc
        cd /work
        for d in *.deb; do
            rm -f "/out/${d%%_*}"_*.deb
            cp "$d" /out/
        done
        ls -l /work/*.deb
    '
