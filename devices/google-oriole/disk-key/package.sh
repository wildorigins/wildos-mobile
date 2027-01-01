#!/usr/bin/env bash
# Builds km-seal (build.sh) and packages it with the keyscript and its
# initramfs parts as wild-keyseal, for the Pixel's own package folder: the
# chip-sealed disk key (docs/disk-key-design.md). device.conf points the
# crypttab keyscript at it.
#
#   devices/google-oriole/disk-key/package.sh [DEBS_DIR]   (default: build/oriole/debs/arm64)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
debs=$(realpath -m "${1:-$repo/build/oriole/debs/arm64}")
version=0.1.0

"$here/build.sh" "$here/out"

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
install -D -m 755 "$here/out/km-seal" "$root/usr/libexec/wild-keyseal/km-seal"
install -D -m 755 "$here/initramfs/keyscript" "$root/usr/share/wild-keyseal/keyscript"
install -D -m 755 "$here/initramfs/hook" "$root/usr/share/initramfs-tools/hooks/wild-keyseal"
install -D -m 755 "$here/initramfs/init-premount" \
    "$root/usr/share/initramfs-tools/scripts/init-premount/wild-keyseal"
install -D -m 755 "$here/initramfs/local-bottom" \
    "$root/usr/share/initramfs-tools/scripts/local-bottom/wild-keyseal"
install -D -m 644 "$here/out/km-seal.NOTICE" "$root/usr/share/doc/wild-keyseal/NOTICE"

mkdir -p "$root/DEBIAN"
chmod -R u=rwX,go=rX "$root"
cat > "$root/DEBIAN/control" <<CTL
Package: wild-keyseal
Version: $version
Architecture: arm64
Maintainer: Wild OS <dev@wildos.invalid>
Section: admin
Priority: optional
Depends: wild-unlock, cryptsetup-initramfs
Description: Pixel 6 disk key sealed by the chip
 Opens the encrypted data partition at power on with a key KeyMint in
 Trusty unseals, so the phone asks for no PIN before it starts. The PIN
 keyslot stays as the fallback when the chip cannot unseal.
CTL
echo "activate-noawait update-initramfs" > "$root/DEBIAN/triggers"
chmod 644 "$root/DEBIAN/control" "$root/DEBIAN/triggers"

mkdir -p "$debs"
rm -f "$debs"/wild-keyseal_*.deb
dpkg-deb --root-owner-group -Zxz -b "$root" "$debs/wild-keyseal_${version}_arm64.deb" >/dev/null
echo "$debs/wild-keyseal_${version}_arm64.deb"
