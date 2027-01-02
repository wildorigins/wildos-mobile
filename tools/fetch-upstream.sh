#!/usr/bin/env bash
# Fetches a package's pinned upstream source into DEST/src.
#   tools/fetch-upstream.sh PACKAGE_DIR DEST_DIR
#
# upstream.conf gives either a tarball (UPSTREAM_URL + UPSTREAM_SHA256) or a
# git repository (UPSTREAM_GIT + UPSTREAM_COMMIT, submodules included).
# Either way the source is checked against the pin before it is used.
#
# UPSTREAM_LAYOUT=top unpacks a tarball into DEST itself, beside debian/,
# instead of DEST/src: for Debian's own packaging taken as it is, whose
# quilt patches name the source's files from the top. A debian/ folder in
# the tarball is left out, so ours is the one built.
set -euo pipefail

pkg_dir="$1"
dest="$2"
UPSTREAM_URL=""
UPSTREAM_SHA256=""
UPSTREAM_GIT=""
UPSTREAM_COMMIT=""
UPSTREAM_SUBDIR=""
UPSTREAM_LAYOUT=""
# shellcheck source=/dev/null
. "$pkg_dir/upstream.conf"

cache="${WILDOS_CACHE:-$(cd "$(dirname "$0")/.." && pwd)/build/cache}"
mkdir -p "$cache"
if [ "$UPSTREAM_LAYOUT" != top ]; then
    rm -rf "$dest/src"
    mkdir -p "$dest/src"
fi

# A local checkout instead of the pin, for source published only on a
# branch so far (wildos-link): WILDOS_UPSTREAM_DIR_<name, - as _> is the
# folder to build, copied to UPSTREAM_SUBDIR. tools/build.sh mounts it.
override="WILDOS_UPSTREAM_DIR_${UPSTREAM_NAME//-/_}"
if [ -n "${!override:-}" ]; then
    mkdir -p "$dest/src/${UPSTREAM_SUBDIR:-}"
    tar -C "${!override}" --exclude=.git -cf - . | tar -C "$dest/src/${UPSTREAM_SUBDIR:-}" -xf -
    echo "$UPSTREAM_NAME: built from ${!override}, not the pin" >&2
    exit 0
fi

if [ -n "$UPSTREAM_GIT" ]; then
    # Cached clones live on the container's filesystem view of build/cache;
    # git refuses repositories owned by another uid without this.
    export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
    repo="$cache/${UPSTREAM_NAME}.git-${UPSTREAM_COMMIT}"
    if [ ! -d "$repo/.git" ]; then
        rm -rf "$repo"
        if [ -n "$UPSTREAM_SUBDIR" ]; then
            # One folder of a big repository: the whole desktop history is
            # over 13 GB, and the commit still pins what is in the folder.
            # Renamed when complete, so a fetch cut off is not taken for one.
            rm -rf "$repo.part"
            git init --quiet "$repo.part"
            git -C "$repo.part" remote add origin "$UPSTREAM_GIT"
            git -C "$repo.part" sparse-checkout set "$UPSTREAM_SUBDIR"
            git -C "$repo.part" fetch --quiet --depth 1 --filter=blob:none origin "$UPSTREAM_COMMIT"
            git -C "$repo.part" checkout --quiet "$UPSTREAM_COMMIT"
            mv "$repo.part" "$repo"
        else
            git clone --quiet --no-checkout "$UPSTREAM_GIT" "$repo"
            git -C "$repo" checkout --quiet "$UPSTREAM_COMMIT"
        fi
        git -C "$repo" submodule --quiet update --init --recursive --depth 1
    fi
    actual="$(git -C "$repo" rev-parse HEAD)"
    [ "$actual" = "$UPSTREAM_COMMIT" ] \
        || { echo "$UPSTREAM_NAME: expected $UPSTREAM_COMMIT, got $actual" >&2; exit 1; }
    tar -C "$repo" --exclude=.git -cf - . | tar -C "$dest/src" -xf -
    exit 0
fi

tarball="$cache/${UPSTREAM_NAME}-${UPSTREAM_VERSION}.${UPSTREAM_URL##*.}"
if [ ! -f "$tarball" ]; then
    curl -fsSL -o "$tarball.part" "$UPSTREAM_URL"
    mv "$tarball.part" "$tarball"
fi
echo "${UPSTREAM_SHA256}  ${tarball}" | sha256sum -c --quiet - \
    || { echo "hash mismatch for $tarball" >&2; rm -f "$tarball"; exit 1; }

if [ "$UPSTREAM_LAYOUT" = top ]; then
    tar -xf "$tarball" -C "$dest" --strip-components=1 --exclude='*/debian' --exclude='*/debian/*'
    exit 0
fi

case "$tarball" in
    *.zip) unzip -q "$tarball" -d "$dest/src" ;;
    *) tar -xf "$tarball" -C "$dest/src" --strip-components=1 ;;
esac
