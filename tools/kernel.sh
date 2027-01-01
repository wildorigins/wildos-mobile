#!/usr/bin/env bash
# Builds a device family's kernel and firmware packages: Mobian's kernel
# source package plus our config fragments, and only the firmware blobs the
# phones load. On the host it re-runs itself in the build container, like
# tools/build.sh.
#
#   tools/kernel.sh [-f FAMILY] config        configure and check the fragments
#   tools/kernel.sh [-f FAMILY] build         kernel and firmware packages
#   tools/kernel.sh [-f FAMILY] firmware      firmware package only
#   tools/kernel.sh [-f FAMILY] check-update  exit 3 if Mobian has a newer kernel
#   tools/kernel.sh [-f FAMILY] bump          move the pin to Mobian's newest
#
# FAMILY is a directory under kernel/ (default sdm845). Packages land in
# build/kernel/FAMILY/debs, logs and sizes in build/kernel/FAMILY/.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONTAINER_IMAGE="${WILDOS_CONTAINER_IMAGE:-wildos-mobile-build:dev}"
MOBIAN_REPO="https://repo.mobian.org"
# Mobian keeps only its newest upload of a kernel, so the source we pin goes
# from there with the next one. Our own copy; the .dsc hash covers both.
SOURCE_MIRROR="https://dl.wildos.io/mobile/kernel-source"
# Suites searched for the source; a family can name others in kernel.conf.
MOBIAN_SUITES="trixie-updates trixie"
FIRMWARE_GIT="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain"

family=sdm845
command=""
while [ $# -gt 0 ]; do
    case "$1" in
        -f|--family) family="${2:?--family needs a value}"; shift 2 ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
        -*) echo "kernel.sh: unknown option '$1'" >&2; exit 2 ;;
        *) command="$1"; shift ;;
    esac
done
[ -n "$command" ] || { sed -n '2,15p' "$0"; exit 2; }

die() { echo "kernel.sh: $*" >&2; exit 1; }
log() { echo "==> $*" >&2; }

fam_dir="$REPO_ROOT/kernel/$family"
[ -f "$fam_dir/kernel.conf" ] || die "no kernel/$family/kernel.conf"

if [ "${WILDOS_IN_CONTAINER:-0}" != 1 ]; then
    engine="${WILDOS_ENGINE:-}"
    if [ -z "$engine" ]; then
        if command -v podman >/dev/null; then engine=podman; else engine=docker; fi
    fi
    args=(run --rm -i -v "$REPO_ROOT:/src" -w /src -e WILDOS_IN_CONTAINER=1
          -e "WILDOS_KERNEL_JOBS=${WILDOS_KERNEL_JOBS:-}")
    [ -t 0 ] && [ -t 1 ] && args+=(-t)
    [ "$engine" = podman ] && args+=(--security-opt label=disable)
    exec "$engine" "${args[@]}" "$CONTAINER_IMAGE" tools/kernel.sh -f "$family" "$command"
fi

# shellcheck source=/dev/null
. "$fam_dir/kernel.conf"
out="$REPO_ROOT/build/kernel/$family"
cache="${WILDOS_CACHE:-$REPO_ROOT/build/cache}/kernel"
mkdir -p "$out/debs" "$cache"
# A Windows checkout mounted into WSL is slow and reports every file as mode
# 777, so the source tree lives on the container's own filesystem.
work=/tmp/kernel-work
mkdir -p "$work"

apt_ready=0
apt_setup() {
    [ "$apt_ready" = 1 ] && return
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends mobian-archive-keyring gpgv dpkg-dev quilt zstd >/dev/null
    apt_ready=1
}

# Mobian's Sources index, checked against the archive's signed InRelease.
mobian_sources() {
    local suite="$1" dir
    dir="$cache/meta/$suite"
    mkdir -p "$dir"
    curl -fsSL -o "$dir/InRelease" "$MOBIAN_REPO/dists/$suite/InRelease"
    local keyring
    keyring="$(find /usr/share/keyrings -name 'mobian-archive-keyring.*' | head -n1)"
    gpgv --keyring "$keyring" "$dir/InRelease" 2>/dev/null \
        || die "InRelease for $suite does not verify with mobian-archive-keyring"
    curl -fsSL -o "$dir/Sources.gz" "$MOBIAN_REPO/dists/$suite/main/source/Sources.gz"
    local want
    want="$(awk '/^SHA256:/{s=1;next} /^[A-Z]/{s=0} s && $3=="main/source/Sources.gz"{print $1}' "$dir/InRelease")"
    echo "$want  $dir/Sources.gz" | sha256sum -c --quiet - || die "Sources.gz for $suite does not match InRelease"
    zcat "$dir/Sources.gz"
}

latest_version() {
    local suite
    for suite in $MOBIAN_SUITES; do
        mobian_sources "$suite" | awk -v p="$MOBIAN_SOURCE" '/^Package: /{ok=($2==p)} ok && /^Version: /{print $2}'
    done | sort -V | tail -n1
}

pool_url() { echo "$MOBIAN_REPO/pool/main/${MOBIAN_SOURCE:0:1}/$MOBIAN_SOURCE"; }

# From Mobian while it has the file, else from our copy.
fetch_file() {
    [ -f "$cache/$1" ] && return
    log "downloading $1"
    curl -fsSL -o "$cache/$1.part" "$(pool_url)/$1" \
        || curl -fsSL -o "$cache/$1.part" "$SOURCE_MIRROR/$1" \
        || die "$1 is neither at Mobian nor at $SOURCE_MIRROR"
    mv "$cache/$1.part" "$cache/$1"
}

fetch_source() {
    apt_setup
    local dsc="${MOBIAN_SOURCE}_${MOBIAN_VERSION}.dsc" f
    fetch_file "$dsc"
    echo "$MOBIAN_DSC_SHA256  $cache/$dsc" | sha256sum -c --quiet - \
        || { rm -f "$cache/$dsc"; die "$dsc does not match MOBIAN_DSC_SHA256"; }
    awk '/^Checksums-Sha256:/{s=1;next} /^[A-Z]/{s=0} s{print $3}' "$cache/$dsc" | while read -r f; do
        fetch_file "$f"
    done
    rm -rf "$work/src"
    # dpkg-source checks every tarball against the pinned .dsc and applies
    # Mobian's patch series.
    dpkg-source -x "$cache/$dsc" "$work/src" >/dev/null
}

# Fails when a fragment line did not make it into the final .config: an
# option that was renamed, lost its dependencies, or is selected by
# something else. This is what keeps the fragments honest across bumps.
check_config() {
    local config="$1" frag k v got bad=0
    for frag in $FRAGMENTS; do
        while IFS='=' read -r k v; do
            case "$k" in CONFIG_*) ;; *) continue ;; esac
            v="${v%$'\r'}"
            got="$(grep -E "^$k=" "$config" || true)"
            if [ "$v" = n ]; then
                [ -z "$got" ] || { echo "  $frag: $k wanted off, got ${got#*=}" >&2; bad=1; }
            elif [ "$got" != "$k=$v" ]; then
                echo "  $frag: $k wanted $v, got ${got:-off}" >&2; bad=1
            fi
        done < "$REPO_ROOT/kernel/$frag"
    done
    [ "$bad" = 0 ] || die "config fragments do not apply cleanly (see above)"
}

prepare_tree() {
    local frag p
    fetch_source
    # Our own patches, on top of Mobian's series, kept per source package
    # (kernel/FAMILY/patches/MOBIAN_SOURCE): a patch for one kernel line
    # rarely applies to the next.
    for p in "$fam_dir/patches/$MOBIAN_SOURCE"/*.patch; do
        [ -f "$p" ] || continue
        patch -s -p1 -d "$work/src" < "$p" || die "$(basename "$p") does not apply"
        log "applied $(basename "$p")"
    done
    for frag in $FRAGMENTS; do
        cp "$REPO_ROOT/kernel/$frag" "$work/src/arch/arm64/configs/$(basename "$frag")"
    done
}

fragment_names() {
    local frag names=""
    for frag in $FRAGMENTS; do names="$names $(basename "$frag")"; done
    echo "$names"
}

cmd_config() {
    prepare_tree
    apt-get install -y -qq --no-install-recommends bc bison flex libssl-dev >/dev/null
    rm -rf "$work/o-config"
    if [ -d "$work/src/debian/config" ]; then
        # 7.x packaging: no defconfig in the tree, the package's own config
        # files one after another (CONFIGS in its debian/rules), ours last.
        local f files=""
        for f in debian debian.arm64 mobian "$family"; do files="$files $work/src/debian/config/$f.config"; done
        for f in $FRAGMENTS; do files="$files $REPO_ROOT/kernel/$f"; done
        mkdir -p "$work/o-config"
        # shellcheck disable=SC2086
        cat $files > "$work/o-config/.config"
        make -s -C "$work/src" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O="$work/o-config" \
            olddefconfig >/dev/null 2>"$out/config.log" || { tail -20 "$out/config.log" >&2; die "could not configure the kernel"; }
    else
        # shellcheck disable=SC2046
        make -s -C "$work/src" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O="$work/o-config" \
            "$DEFCONFIG" $(fragment_names) >/dev/null
    fi
    check_config "$work/o-config/.config"
    cp "$work/o-config/.config" "$out/config-$KERNEL_RELEASE"
    log "fragments apply cleanly; config in build/kernel/$family/config-$KERNEL_RELEASE"
}

# Mobian's packaging builds the package; three small edits point it at our
# release name, our fragments and our package relations. Each edit is
# checked, so a change in Mobian's packaging stops the build here.
patch_packaging() {
    local d="$work/src/debian" version
    version="${MOBIAN_VERSION}+wildos${WILDOS_REVISION}"

    sed -i "s/^KREL=\$(KVER)-\$(KVENDOR)\$/KREL=$KERNEL_RELEASE/" "$d/rules"
    grep -qx "KREL=$KERNEL_RELEASE" "$d/rules" || die "Mobian's debian/rules no longer sets KREL as expected"

    if grep -q '^CONFIGS= ' "$d/rules"; then
        # 7.x packaging: the .config is debian/config/*.config, concatenated
        # in the order CONFIGS lists them; ours go last, so they win.
        local frag
        for frag in $FRAGMENTS; do cp "$REPO_ROOT/kernel/$frag" "$d/config/$(basename "$frag")"; done
        sed -i "s/^\t\$(KVENDOR).config\$/\t\$(KVENDOR).config$(fragment_names)/" "$d/rules"
        grep -q "^\s\$(KVENDOR).config$(fragment_names)\$" "$d/rules" || die "Mobian's debian/rules no longer lists its config fragments as expected"
    else
        sed -i "s/^\t\$(BUILD) \$(KVENDOR)_defconfig\$/\t\$(BUILD) \$(KVENDOR)_defconfig$(fragment_names)/" "$d/rules"
        grep -q "_defconfig$(fragment_names)\$" "$d/rules" || die "Mobian's debian/rules no longer builds the defconfig as expected"
    fi

    sed -i "s/^Provides: wireguard-modules (= 1.0.0)\$/Provides: wireguard-modules (= 1.0.0), $REPLACES_PACKAGE\nConflicts: $REPLACES_PACKAGE\nReplaces: $REPLACES_PACKAGE/" "$d/control.in"
    grep -q "^Conflicts: $REPLACES_PACKAGE\$" "$d/control.in" || die "Mobian's debian/control.in changed; package relations not added"
    # 7.x builds Rust code. rust-src is the toolchain's source, the same on
    # every architecture, but unlike rustc and bindgen it lacks ":native",
    # which a cross build (amd64 to arm64) needs to find it.
    if grep -q '^ rust-src (' "$d/control.in"; then
        sed -i 's/^ rust-src (/ rust-src:native (/' "$d/control.in"
        grep -q '^ rust-src:native (' "$d/control.in" || die "could not mark rust-src native"
    fi
    sed -i "s/^Description: Linux @KVER@ for @KVENDOR@ devices\$/Description: Linux @KVER@ for @KVENDOR@ devices, Wild OS configuration/" "$d/control.in"

    # The source name follows KREL in control.in, so the changelog must too.
    {
        echo "linux-$KERNEL_RELEASE ($version) trixie; urgency=medium"
        echo
        echo "  * Mobian $MOBIAN_SOURCE $MOBIAN_VERSION with the Wild OS fragments:$(fragment_names)"
        echo
        echo " -- Wild OS <dev@wildos.invalid>  $(date -R -d "@${SOURCE_DATE_EPOCH:-$(date +%s)}")"
        echo
        cat "$d/changelog"
    } > "$d/changelog.new"
    mv "$d/changelog.new" "$d/changelog"
    rm -f "$d/control"
    make -s -C "$work/src" -f debian/rules debian/control
}

cmd_kernel() {
    prepare_tree
    patch_packaging
    log "installing build dependencies"
    apt-get build-dep -y -q -a arm64 -Pcross "$work/src" > "$out/build-dep.log" 2>&1 \
        || { tail -20 "$out/build-dep.log" >&2; die "build dependencies failed"; }
    # A fragment line that does not take shows up now, not after the build.
    if grep -q '^\.config:' "$work/src/debian/rules"; then
        make -s -C "$work/src" -f debian/rules .config DEB_BUILD_PROFILES=cross DEB_HOST_ARCH=arm64 \
            DEB_HOST_GNU_TYPE=aarch64-linux-gnu >/dev/null 2>"$out/config.log" \
            || { tail -20 "$out/config.log" >&2; die "could not configure the kernel"; }
        check_config "$work/src/.config"
    fi
    local jobs="${WILDOS_KERNEL_JOBS:-$(nproc)}" start end
    log "building $KERNEL_RELEASE with $jobs jobs (log: build/kernel/$family/build.log)"
    start="$(date +%s)"
    (
        cd "$work/src"
        DEB_BUILD_OPTIONS="parallel=$jobs nocheck" DEB_BUILD_PROFILES=cross \
            dpkg-buildpackage -a arm64 -Pcross,nocheck -us -uc -b -d
    ) > "$out/build.log" 2>&1 || { tail -40 "$out/build.log" >&2; die "kernel build failed"; }
    end="$(date +%s)"
    check_config "$work/src/.config"
    cp "$work/src/.config" "$out/config-$KERNEL_RELEASE"
    rm -f "$out/debs"/linux-*.deb
    cp "$work"/linux-*"$KERNEL_RELEASE"_*.deb "$out/debs/"
    report "$((end - start))"
}

report() {
    local secs="$1" deb img x
    deb="$(find "$out/debs" -name "linux-image-${KERNEL_RELEASE}_*.deb" | head -n1)"
    x="$work/report"
    rm -rf "$x"; mkdir -p "$x"
    dpkg-deb -x "$deb" "$x"
    img="$(ls "$x/boot"/vmlinuz-*)"
    {
        echo "kernel:          $KERNEL_RELEASE ($MOBIAN_SOURCE $MOBIAN_VERSION + fragments)"
        echo "build time:      ${secs} s with ${WILDOS_KERNEL_JOBS:-$(nproc)} jobs"
        echo "vmlinuz:         $(stat -c %s "$img") bytes"
        echo "modules:         $(find "$x" -name '*.ko*' | wc -l)"
        echo "modules on disk: $(du -sbc "$x"/usr/lib/modules "$x"/lib/modules 2>/dev/null | tail -n1 | cut -f1) bytes"
        echo "package:         $(stat -c %s "$deb") bytes ($(basename "$deb"))"
        for x2 in "$x"/usr/lib/linux-image-*/qcom/sdm845-oneplus-*.dtb; do
            echo "dtb:             $(stat -c %s "$x2") bytes ($(basename "$x2"))"
        done
    } | tee "$out/sizes.txt"
}

cmd_firmware() {
    # shellcheck source=/dev/null
    . "$fam_dir/firmware.conf"
    local pkg="$work/fw/$FIRMWARE_PACKAGE" fwcache="$cache/linux-firmware-$LINUX_FIRMWARE_TAG"
    local sum path entry version
    version="${LINUX_FIRMWARE_TAG}-${FIRMWARE_REVISION}"
    rm -rf "$work/fw"; mkdir -p "$pkg/DEBIAN" "$pkg/usr/share/doc/$FIRMWARE_PACKAGE" "$fwcache"
    fetch_fw() {
        local want="$1" file="$2"
        mkdir -p "$fwcache/$(dirname "$file")"
        if [ ! -f "$fwcache/$file" ]; then
            curl -fsSL -o "$fwcache/$file.part" "$FIRMWARE_GIT/$file?h=$LINUX_FIRMWARE_TAG"
            mv "$fwcache/$file.part" "$fwcache/$file"
        fi
        echo "$want  $fwcache/$file" | sha256sum -c --quiet - || { rm -f "$fwcache/$file"; die "$file does not match its pin"; }
    }
    while read -r sum path; do
        case "$sum" in ''|'#'*) continue ;; esac
        fetch_fw "$sum" "$path"
        install -D -m 0644 "$fwcache/$path" "$pkg/usr/lib/firmware/$path"
    done < "$fam_dir/firmware.list"
    while read -r entry; do
        fetch_fw "${entry%%:*}" "${entry#*:}"
        install -m 0644 "$fwcache/${entry#*:}" "$pkg/usr/share/doc/$FIRMWARE_PACKAGE/$(echo "${entry#*:}" | tr / -)"
    done <<< "$FIRMWARE_LICENSES"
    cat > "$pkg/usr/share/doc/$FIRMWARE_PACKAGE/copyright" <<EOT
Files from linux-firmware ($FIRMWARE_GIT), tag $LINUX_FIRMWARE_TAG.
Redistributable; see LICENSE.qcom, qcom-NOTICE.txt,
LICENSE.QualcommAtheros_ath10k and qca-NOTICE.txt in this directory.
EOT
    cat > "$pkg/DEBIAN/control" <<EOT
Package: $FIRMWARE_PACKAGE
Version: $version
Architecture: all
Maintainer: Wild OS <dev@wildos.invalid>
Section: non-free-firmware/kernel
Priority: optional
Provides: firmware-qcom-soc, firmware-atheros
Conflicts: firmware-qcom-soc, firmware-atheros
Replaces: firmware-qcom-soc, firmware-atheros
Installed-Size: $(du -sk "$pkg/usr" | cut -f1)
Description: Firmware the OnePlus 6 and 6T load from the OS
 The Adreno 630 microcode, the WCN3990 Wi-Fi board data and the Bluetooth
 patch, and nothing else. Device-signed firmware comes from the phone's own
 partitions through droid-juicer. Replaces firmware-qcom-soc and
 firmware-atheros, which ship blobs for every Qualcomm board.
EOT
    rm -f "$out/debs/${FIRMWARE_PACKAGE}"_*.deb
    dpkg-deb --root-owner-group -Zxz -b "$pkg" "$out/debs/${FIRMWARE_PACKAGE}_${version}_all.deb" >/dev/null
    log "firmware: $(du -sb "$pkg/usr/lib/firmware" | cut -f1) bytes of blobs in $(basename "$out"/debs/"${FIRMWARE_PACKAGE}"_*.deb)"
}

cmd_check_update() {
    apt_setup
    local latest
    latest="$(latest_version)"
    [ -n "$latest" ] || die "$MOBIAN_SOURCE not found in Mobian's archive"
    if dpkg --compare-versions "$latest" gt "$MOBIAN_VERSION"; then
        echo "$MOBIAN_SOURCE: Mobian has $latest, we pin $MOBIAN_VERSION"
        return 3
    fi
    echo "$MOBIAN_SOURCE: $MOBIAN_VERSION is current"
}

cmd_bump() {
    apt_setup
    local latest dsc sum
    latest="$(latest_version)"
    dpkg --compare-versions "$latest" gt "$MOBIAN_VERSION" || { echo "already at $MOBIAN_VERSION"; return; }
    dsc="${MOBIAN_SOURCE}_${latest}.dsc"
    curl -fsSL -o "$cache/$dsc" "$(pool_url)/$dsc"
    # The .dsc is trusted through the signed Sources index, not by itself.
    sum="$(sha256sum "$cache/$dsc" | cut -d' ' -f1)"
    for suite in $MOBIAN_SUITES; do zcat "$cache/meta/$suite/Sources.gz"; done \
        | awk -v p="$MOBIAN_SOURCE" -v v="$latest" '/^Package: /{ok=($2==p)} ok && /^Version: /{m=($2==v)} ok && m && /^Checksums-Sha256:/{s=1;next} /^[A-Z]/{s=0} s{print $1, $3}' \
        | grep -qx "$sum $dsc" || die "$dsc does not match Mobian's signed Sources index"
    sed -i -e "s/^MOBIAN_VERSION=.*/MOBIAN_VERSION=$latest/" \
           -e "s/^MOBIAN_DSC_SHA256=.*/MOBIAN_DSC_SHA256=$sum/" \
           -e "s/^WILDOS_REVISION=.*/WILDOS_REVISION=1/" "$fam_dir/kernel.conf"
    echo "pinned $MOBIAN_SOURCE $latest; run: tools/kernel.sh -f $family build"
}

case "$command" in
    config) cmd_config ;;
    build) cmd_kernel; cmd_firmware ;;
    firmware) cmd_firmware ;;
    check-update) cmd_check_update ;;
    bump) cmd_bump ;;
    *) die "unknown command '$command'" ;;
esac
