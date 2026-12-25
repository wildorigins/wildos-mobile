#!/bin/sh
# Seals the built tree into the system image: /etc, /var, /home and /root
# move to /usr/share/factory (the state a phone starts from), and /usr
# becomes one erofs image. tools/wild-release adds dm-verity and signs it.
#   seal.sh IMAGE_NAME             in the image build (ROOTDIR, ARTIFACTDIR)
#   seal.sh IMAGE_NAME ROOT OUT    on a tree that is already sealed or not
set -e

root="${2:-$ROOTDIR}"
out="${3:-$ARTIFACTDIR/$1.system.erofs}"
factory="$root/usr/share/factory"

if [ -d "$root/etc" ] && [ ! -d "$factory/etc" ]; then
    rm -rf "$root"/var/tmp/* "$root"/tmp/* "$root"/var/cache/apt/*
    mkdir -p "$factory"
    for d in etc var home root; do
        [ -d "$root/$d" ] && mv "$root/$d" "$factory/$d"
    done
fi

# Fixed creation time and UUID from the release, so two builds of the same
# tree give the same image and an update's unchanged blocks stay identical.
version="$(sed -n 's/^IMAGE_VERSION=//p' "$root/usr/lib/os-release")"
uuid="$(printf '%s' "wildos-system-$version" | sha256sum | sed 's/^\(.\{8\}\)\(.\{4\}\)\(.\{4\}\)\(.\{4\}\)\(.\{12\}\).*/\1-\2-\3-\4-\5/')"
rm -f "$out"
mkfs.erofs -zlz4hc -T0 --mkfs-time -U "$uuid" -L wildos-system "$out" "$root/usr"
ls -l "$out"
