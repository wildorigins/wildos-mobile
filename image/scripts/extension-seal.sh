#!/bin/sh
# Packs the tree extension-install.sh collected into wildos-NAME.raw, erofs
# made the way seal.sh makes the system image: a fixed time and a UUID
# from the release, so the same release gives the same image.
#   extension-seal.sh NAME
set -e
name="$1"
tree="$ROOTDIR/var/tmp/wildos-ext/$name"
out="$ARTIFACTDIR/wildos-$name.raw"
version="$(sed -n 's/^IMAGE_VERSION=//p' "$ROOTDIR/usr/lib/os-release")"
uuid="$(printf '%s' "wildos-$name-$version" | sha256sum | sed 's/^\(.\{8\}\)\(.\{4\}\)\(.\{4\}\)\(.\{4\}\)\(.\{12\}\).*/\1-\2-\3-\4-\5/')"
rm -f "$out"
mkfs.erofs -zlz4hc -T0 --mkfs-time -U "$uuid" -L "wildos-$name" "$out" "$tree"
cp "$ROOTDIR/var/tmp/wildos-ext/$name.files" "$ARTIFACTDIR/wildos-$name.files"
ls -l "$out"
