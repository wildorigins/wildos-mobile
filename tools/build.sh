#!/usr/bin/env bash
# Single entry point for building and testing Wild OS Mobile.
# On the host it re-runs itself inside the build container, so the only host
# requirements are bash, a container engine and (for image builds) /dev/kvm.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONTAINER_IMAGE="${WILDOS_CONTAINER_IMAGE:-wildos-mobile-build:dev}"

device="qemu-virt"
out_dir=""
engine="${WILDOS_ENGINE:-}"
rebuild_rootfs=0
headless=0
persist=0
version="${WILDOS_VERSION:-}"
command=""
extra_args=()

usage() {
    cat <<'EOF'
Usage: tools/build.sh [options] <command> [-- extra args]

Build and test Wild OS Mobile. Everything runs inside the build container.

Commands:
  container     Build the build container image (runs on the host)
  image         Build a bootable image for --device
  packages      Build our Debian packages from packages/
  extension     Build the system extensions (image/extensions/) for the
                release --version (default: the newest built) and sign them
  run           Boot the built image in QEMU in a window
  test-boot     Boot the image headless and check it reaches the lock screen
  lint          Check shell scripts, recipes and CI files
  release       Run tools/wild-release in the container (after --: publish,
                serve...; paths relative to the repo)
  shell         Open a shell in the build container
  clean         Remove build output (keeps the cached rootfs unless --all)

Options:
  -d, --device NAME   Target device: qemu-virt (default; the phone's arm64,
                      emulated), qemu-x86 (x86_64 preview, fast with KVM).
                      oneplus-fajita (OnePlus 6T), google-oriole (Pixel 6);
                      oneplus-enchilada is planned for M5.
  -o, --out DIR       Where build output goes (default: build/ in the repo)
      --engine NAME   Container engine: podman or docker
                      (default: podman if installed, else docker)
      --rebuild-rootfs  Rebuild the rootfs tarball instead of reusing it
      --headless      run: no window, serial console on the terminal
      --persist       run: keep changes made inside the VM (default: discard)
      --version V     image: the release version (default: the UTC time,
                      YYYY.MM.DD.HHMM); see docs/updates.md
      --all           clean: also remove the cached rootfs
  -h, --help          Show this help

Examples:
  tools/build.sh container
  tools/build.sh image
  tools/build.sh run
  tools/build.sh test-boot
EOF
}

die() { echo "build.sh: $*" >&2; exit 1; }
log() { echo "==> $*" >&2; }

clean_all=0
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        -d|--device) device="${2:?--device needs a value}"; shift 2 ;;
        -o|--out) out_dir="${2:?--out needs a value}"; shift 2 ;;
        --engine) engine="${2:?--engine needs a value}"; shift 2 ;;
        --rebuild-rootfs) rebuild_rootfs=1; shift ;;
        --headless) headless=1; shift ;;
        --persist) persist=1; shift ;;
        --version) version="${2:?--version needs a value}"; shift 2 ;;
        --all) clean_all=1; shift ;;
        --) shift; extra_args=("$@"); break ;;
        -*) die "unknown option '$1' (see --help)" ;;
        *)
            [ -z "$command" ] || die "only one command at a time ('$command' and '$1')"
            command="$1"; shift ;;
    esac
done

[ -n "$command" ] || { usage; exit 1; }

case "$device" in
    qemu-virt|qemu-x86|google-oriole|oneplus-fajita) ;;
    oneplus-enchilada)
        die "device '$device' is planned for milestone M5; see devices/$device/README.md" ;;
    *) die "unknown device '$device' (see devices/)" ;;
esac

# Inside the container the repo is always at /src and output under /src/build
# unless --out points elsewhere.
in_container() { [ "${WILDOS_IN_CONTAINER:-0}" = "1" ]; }

pick_engine() {
    if [ -n "$engine" ]; then
        command -v "$engine" >/dev/null || die "container engine '$engine' not found"
        return
    fi
    if command -v podman >/dev/null; then engine=podman
    elif command -v docker >/dev/null; then engine=docker
    else die "no container engine found; install podman (or docker)"
    fi
}

# Key folders are named from the repository, or by their full path.
key_dir() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s' "$REPO_ROOT/$1" ;;
    esac
}

# Re-run this script inside the build container with the same arguments.
run_in_container() {
    pick_engine
    "$engine" image inspect "$CONTAINER_IMAGE" >/dev/null 2>&1 \
        || die "build container '$CONTAINER_IMAGE' missing; run: tools/build.sh container"

    local args=(run --rm -i -v "$REPO_ROOT:/src" -w /src -e WILDOS_IN_CONTAINER=1)
    # A git worktree keeps its git data in the main checkout; the container
    # reads file modes from it, so it is there too, read only.
    if [ -f "$REPO_ROOT/.git" ]; then
        local gitdir
        gitdir="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)"
        args+=(-v "$gitdir:$gitdir:ro")
    fi
    [ -n "${WILDOS_JOBS:-}" ] && args+=(-e "WILDOS_JOBS=$WILDOS_JOBS")
    local kv
    for kv in WILDOS_UPDATE_KEYS WILDOS_KEYRING_KEYS WILDOS_DEV_IMAGE; do
        [ -n "${!kv:-}" ] && args+=(-e "$kv=${!kv}")
    done
    # A worktree uses the main checkout's keys by their full path, read only.
    case "${WILDOS_UPDATE_KEYS:-}" in
        /*) args+=(-v "$WILDOS_UPDATE_KEYS:$WILDOS_UPDATE_KEYS:ro") ;;
    esac
    # A local upstream checkout (tools/fetch-upstream.sh), mounted read-only.
    local var
    for var in $(compgen -e | grep '^WILDOS_UPSTREAM_DIR_' || true); do
        args+=(-v "${!var}:/upstream/$var:ro" -e "$var=/upstream/$var")
    done
    [ -t 0 ] && [ -t 1 ] && args+=(-t)
    [ "$engine" = podman ] && args+=(--security-opt label=disable)

    # fakemachine boots a small KVM guest to build images without root on the host.
    if [ -e /dev/kvm ]; then
        args+=(--device /dev/kvm)
    elif [ "$command" = image ]; then
        die "/dev/kvm is missing; image builds need KVM (on WSL2, enable nested virtualisation)"
    fi

    if [ -n "$out_dir" ]; then
        local abs_out
        mkdir -p "$out_dir"
        abs_out="$(cd "$out_dir" && pwd)"
        args+=(-v "$abs_out:/out")
    fi

    if [ "$command" = run ] && [ "$headless" = 0 ]; then
        # WSLg keeps its X socket under /mnt/wslg; plain Linux uses /tmp/.X11-unix.
        local xsock=/tmp/.X11-unix
        [ -d /mnt/wslg/.X11-unix ] && xsock=/mnt/wslg/.X11-unix
        [ -n "${DISPLAY:-}" ] || die "no DISPLAY set; use --headless or run from a desktop session"
        args+=(-v "$xsock:/tmp/.X11-unix" -e "DISPLAY=$DISPLAY")
    fi

    local inner=(tools/build.sh -d "$device")
    [ "$rebuild_rootfs" = 1 ] && inner+=(--rebuild-rootfs)
    [ "$headless" = 1 ] && inner+=(--headless)
    [ "$persist" = 1 ] && inner+=(--persist)
    [ -n "$version" ] && inner+=(--version "$version")
    [ "$clean_all" = 1 ] && inner+=(--all)
    [ -n "$out_dir" ] && inner+=(-o /out)
    inner+=("$command")
    [ ${#extra_args[@]} -gt 0 ] && inner+=(-- "${extra_args[@]}")

    exec "$engine" "${args[@]}" "$CONTAINER_IMAGE" "${inner[@]}"
}

cmd_container() {
    pick_engine
    log "building $CONTAINER_IMAGE with $engine"
    "$engine" build -t "$CONTAINER_IMAGE" -f "$REPO_ROOT/tools/container/Containerfile" \
        "$REPO_ROOT/tools/container"
}

# Everything below runs inside the container.

out() { echo "${out_dir:-$REPO_ROOT/build}"; }

cmd_image() {
    local out_root staging
    out_root="$(out)"
    staging="$out_root/recipes/$device"
    mkdir -p "$out_root"

    # debos only sees the recipe's own directory inside fakemachine, so the
    # generic recipes and the device's files are staged into one tree.
    rm -rf "$staging"
    mkdir -p "$staging"
    cp -r "$REPO_ROOT/image/." "$staging/"
    mkdir -p "$staging/device"
    cp -r "$REPO_ROOT/devices/$device/." "$staging/device/"

    # Our packages go into the image; build them first with `packages`.
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"
    # A device may set DEVICE_SLOT_BACKEND to an empty value to say no
    # backend fits (a phone without A/B slots); the slot_backend tag
    # below would otherwise silently substitute gpt for it. Stop
    # instead. An unset variable keeps the default, and every device
    # that sets a backend sets a real one, so nothing else changes.
    if [ "${DEVICE_SLOT_BACKEND+x}" = x ] && [ -z "$DEVICE_SLOT_BACKEND" ]; then
        die "device $device: DEVICE_SLOT_BACKEND is set but empty (no slot backend); not building an image"
    fi
    if ! ls "$out_root/debs/$DEVICE_ARCH"/*.deb >/dev/null 2>&1; then
        die "no $DEVICE_ARCH packages in $out_root/debs/$DEVICE_ARCH; run: tools/build.sh -d $device packages"
    fi
    mkdir -p "$staging/debs"
    cp "$out_root/debs/$DEVICE_ARCH"/*.deb "$staging/debs/"

    # Updates are signed (docs/updates.md). The image gets the certificates
    # only; the keys stay under build/, which git ignores. WILDOS_UPDATE_KEYS
    # (a directory under the repo) signs with the release keys instead of the
    # development ones, and WILDOS_KEYRING_KEYS picks the CA the image trusts
    # when that differs: a development-signed release that trusts the release
    # CA moves a development phone over with one ordinary update.
    local keys; keys="$(key_dir "${WILDOS_UPDATE_KEYS:-build/keys}")"
    local ring; ring="$(key_dir "${WILDOS_KEYRING_KEYS:-${WILDOS_UPDATE_KEYS:-build/keys}}")"
    if [ -z "${WILDOS_UPDATE_KEYS:-}" ]; then
        python3 "$REPO_ROOT/tools/wild-release" keygen --dir "$keys"
    fi
    [ -f "$keys/update-signing.key" ] || die "no update signing key in $keys"
    [ -f "$ring/update-ca.pem" ] || die "no update CA certificate in $ring"
    mkdir -p "$staging/keys"
    cp "$ring/update-ca.pem" "$staging/keys/"
    cp "$keys/update-signing.pem" "$staging/keys/"
    [ -n "$version" ] || version="$(date -u +%Y.%m.%d.%H%M)"
    log "release $version"

    local rootfs="rootfs-${DEVICE_ARCH}-phosh.tar.gz"
    local image_name="wildos-mobile-${device}"
    local debos_args=(
        --artifactdir "$out_root"
        --scratchsize 10G
        --memory 4G
        --cpus "$(nproc)"
        -t "architecture:$DEVICE_ARCH"
        -t "suite:trixie"
        -t "rootfs:$rootfs"
        -t "image:$image_name"
        -t "imagesize:$DEVICE_IMAGE_SIZE"
        -t "password:$DEVICE_DEV_PIN"
        -t "pin:$DEVICE_DEV_PIN"
        -t "pbkdf_memory:$DEVICE_PBKDF_MEMORY"
        -t "pbkdf_iterations:$DEVICE_PBKDF_ITERATIONS"
        -t "keyscript:$DEVICE_KEYSCRIPT"
        -t "keyscript_arg:${DEVICE_KEYSCRIPT_ARG:-none}"
        -t "compositor:${DEVICE_COMPOSITOR:-phoc}"
        -t "version:$version"
        -t "compatible:${DEVICE_COMPATIBLE:-$image_name}"
        -t "server:${DEVICE_UPDATE_SERVER:-}"
        -t "slot_backend:${DEVICE_SLOT_BACKEND:-gpt}"
        -t "boot_part:${DEVICE_BOOT_PART:-boot}"
    )

    if [ "$rebuild_rootfs" = 1 ] || [ ! -f "$out_root/$rootfs" ]; then
        log "building rootfs ($rootfs)"
        debos "${debos_args[@]}" "$staging/rootfs.yaml"
    else
        log "reusing $out_root/$rootfs (pass --rebuild-rootfs to rebuild)"
    fi

    log "building image for $device"
    debos "${debos_args[@]}" "$staging/image.yaml"
    rm -rf "$out_root/recipes"
    # The release: verity, the signed boot image and update bundle, and
    # for the virtual phones the whole A/B disk.
    python3 "$REPO_ROOT/tools/wild-release" image --device "$device" --artifacts "$out_root" \
        --version "$version" --keys "$keys"
    rm -f "$out_root/$image_name.system.erofs"
    log "done: $out_root/$image_name.img, release $version in $out_root/release/$version"
}

# A system extension for a release already built (docs/android-apps.md):
# the release's system image unpacked with its factory /etc and /var put
# back, the extension's packages installed into it by debos, and what that
# added to /usr sealed and signed by tools/wild-release.
cmd_extension() {
    local out_root staging root rel name keys
    out_root="$(out)"
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"
    [ -n "$version" ] || version="$(ls -t "$out_root/release" 2>/dev/null | head -1)"
    rel="$out_root/release/$version"
    [ -f "$rel/system.img" ] || die "no release $version in $out_root/release; build the image first"
    keys="$(key_dir "${WILDOS_UPDATE_KEYS:-build/keys}")"
    [ -f "$keys/update-signing.key" ] || die "no update signing key in $keys"

    root="$(mktemp -d /tmp/extroot.XXXXXX)"
    log "unpacking release $version"
    fsck.erofs --extract="$root/usr" --preserve "$rel/system.img" >/dev/null
    local d
    for d in etc var home root; do
        if [ -d "$root/usr/share/factory/$d" ]; then
            cp -a "$root/usr/share/factory/$d" "$root/$d"
        fi
    done
    for d in bin sbin lib; do
        [ -e "$root/usr/$d" ] && ln -s "usr/$d" "$root/$d"
    done
    mkdir -p "$root/proc" "$root/sys" "$root/dev" "$root/run" "$root/tmp"
    chmod 1777 "$root/tmp"

    staging="$out_root/recipes/extension"
    rm -rf "$staging"
    mkdir -p "$staging/debs"
    cp -r "$REPO_ROOT/image/extension.yaml" "$REPO_ROOT/image/scripts" "$REPO_ROOT/image/extensions" "$staging/"
    # debos unpacks from the artifact directory.
    tar -C "$root" -cf "$out_root/extension-root.tar" .
    rm -rf "$root"

    local list
    for list in "$REPO_ROOT"/image/extensions/*.list; do
        name="$(basename "$list" .list)"
        local p
        rm -f "$staging/debs"/*.deb
        # shellcheck disable=SC2013 # one package name per line, comments cut
        for p in $(sed 's/#.*//' "$list"); do
            ls "$out_root/debs/$DEVICE_ARCH/${p}"_*.deb >/dev/null 2>&1 \
                || die "no $p package in $out_root/debs/$DEVICE_ARCH; run: tools/build.sh -d $device packages -- ..."
            cp "$out_root/debs/$DEVICE_ARCH/${p}"_*.deb "$staging/debs/"
        done
        log "building the $name extension for $version"
        debos --artifactdir "$out_root" --scratchsize 10G --memory 4G --cpus "$(nproc)" \
            -t "architecture:$DEVICE_ARCH" -t "root:extension-root.tar" -t "name:$name" \
            "$staging/extension.yaml"
        python3 "$REPO_ROOT/tools/wild-release" extension --device "$device" --artifacts "$out_root" \
            --version "$version" --name "$name" --keys "$keys"
    done
    rm -rf "$staging" "$out_root/extension-root.tar"
}

cmd_packages() {
    local out_root work debs pkg name found=0
    out_root="$(out)"
    # Build on the container's own filesystem: a Windows checkout mounted
    # into WSL reports every file as mode 777, which dpkg-deb rejects.
    work="$(mktemp -d /tmp/pkgbuild.XXXXXX)"
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"
    debs="$out_root/debs/$DEVICE_ARCH"
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"

    mkdir -p "$debs"
    # No debug symbol packages in the image, and no test runs when
    # cross-building (the test binaries would be arm64).
    # Several builds and emulators share one machine; a build that takes every
    # core starves the rest (WILDOS_JOBS raises it when the machine is free).
    export DEB_BUILD_OPTIONS="noautodbgsym nocheck parallel=${WILDOS_JOBS:-6}"
    # Named packages (after --) or every package with debian/ packaging.
    local wanted=()
    if [ ${#extra_args[@]} -gt 0 ]; then
        for name in "${extra_args[@]}"; do wanted+=("$REPO_ROOT/packages/$name/"); done
    else
        wanted=("$REPO_ROOT"/packages/*/)
    fi
    # The packages already built, as a local apt source, so one of ours can
    # build against another (wild-camera against our libcamera 0.7, which
    # is newer than Debian's, so apt picks it). Only those built from
    # packages/: a device's own debs in the same folder (the Pixel's Mesa,
    # kernel, wild-keyseal) are for its image, and the Pixel's arm64 Mesa
    # in the index made apt unable to install any Qt build dependency.
    if ls "$debs"/*.deb >/dev/null 2>&1; then
        local ours
        ours="$(sed -n 's/^Package: *//p' "$REPO_ROOT"/packages/*/debian/control | sort -u | tr '\n' ' ')"
        (cd "$debs" && dpkg-scanpackages --multiversion . /dev/null 2>/dev/null \
            | awk -v ours=" $ours" 'BEGIN { RS = ""; ORS = "\n\n" }
                { split($0, l, "\n"); sub(/^Package: */, "", l[1]) }
                index(ours, " " l[1] " ")' > Packages)
        echo "deb [trusted=yes] file:$debs ./" > /etc/apt/sources.list.d/wildos-local.list
    fi
    for pkg in "${wanted[@]}"; do
        [ -d "$pkg/debian" ] || continue
        name="$(basename "$pkg")"
        # Packaging made ahead of its source: nothing to build until
        # upstream.conf is pinned.
        if [ -f "$pkg/upstream.conf" ] && grep -q '^UPSTREAM_PENDING=1' "$pkg/upstream.conf"             && ! env | grep -q "^WILDOS_UPSTREAM_DIR_${name//-/_}="; then
            log "skipping $name: its upstream source is not pinned yet (upstream.conf)"
            continue
        fi
        found=1
        log "building $name for $DEVICE_ARCH"
        cp -r "$pkg" "$work/$name"
        # Modes from a Windows checkout are meaningless (all 777); take them
        # from git instead, where debian/rules and scripts are marked +x.
        find "$work/$name" -type d -exec chmod 755 {} +
        find "$work/$name" -type f -exec chmod 644 {} +
        chmod 755 "$work/$name/debian/rules"
        git -c safe.directory='*' -C "$REPO_ROOT" ls-files -s "packages/$name" \
            | awk '$1 == "100755" { print $4 }' \
            | while read -r f; do
                # Skips files deleted in the working tree but still in git.
                f="$work/$name/${f#packages/"$name"/}"
                [ ! -e "$f" ] || chmod 755 "$f"
            done
        if [ -f "$pkg/upstream.conf" ]; then
            "$REPO_ROOT/tools/fetch-upstream.sh" "$pkg" "$work/$name"
        fi
        # Always ask apt: dpkg-checkbuilddeps and dpkg-buildpackage disagree
        # about :native dependencies when cross-building.
        [ -n "${apt_updated:-}" ] || { apt-get update -qq; apt_updated=1; }
        log "installing build dependencies for $name"
        apt-get build-dep -y -q -a "$DEVICE_ARCH" "$work/$name" > "$work/$name.build-dep.log" 2>&1 \
            || { tail -30 "$work/$name.build-dep.log" >&2; die "build dependencies for $name failed"; }
        (cd "$work/$name" && dpkg-buildpackage -a "$DEVICE_ARCH" -us -uc -b)
    done
    if [ "$found" = 0 ]; then
        log "no packages with debian/ packaging yet; nothing to build"
        return
    fi
    # Replace only the packages just built; the image needs all of them.
    for deb in "$work"/*.deb; do
        rm -f "$debs/$(basename "$deb" | cut -d_ -f1)"_*.deb
        cp "$deb" "$debs"/
    done
    log "packages in $debs:"
    ls -1 "$debs" >&2
}

cmd_run() {
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"
    local args=(--image "$(out)/wildos-mobile-${device}.img" --dev-pin "$DEVICE_DEV_PIN" --arch "$DEVICE_ARCH" --screen "$DEVICE_SCREEN")
    [ "$headless" = 1 ] && args+=(--headless)
    [ "$persist" = 1 ] && args+=(--persist)
    exec "$REPO_ROOT/tools/run-qemu.sh" "${args[@]}" "${extra_args[@]}"
}

cmd_test_boot() {
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"
    exec "$REPO_ROOT/tools/test-boot.sh" --image "$(out)/wildos-mobile-${device}.img" \
        --out "$(out)/test-boot" --password "$DEVICE_DEV_PIN" --disk-pin "$DEVICE_DEV_PIN" --arch "$DEVICE_ARCH" \
        "${extra_args[@]}"
}

cmd_lint() {
    exec "$REPO_ROOT/ci/stages/lint.sh"
}

cmd_clean() {
    local out_root
    out_root="$(out)"
    [ -d "$out_root" ] || return 0
    if [ "$clean_all" = 1 ]; then
        rm -rf "${out_root:?}"/*
    else
        find "$out_root" -mindepth 1 -maxdepth 1 ! -name 'rootfs-*.tar.gz' ! -name cache -exec rm -rf {} +
    fi
    log "cleaned $out_root"
}

case "$command" in
    container) cmd_container; exit ;;
esac

if ! in_container; then
    run_in_container
fi

case "$command" in
    image) cmd_image ;;
    packages) cmd_packages ;;
    extension) cmd_extension ;;
    run) cmd_run ;;
    test-boot) cmd_test_boot ;;
    lint) cmd_lint ;;
    release) exec python3 "$REPO_ROOT/tools/wild-release" "${extra_args[@]}" ;;
    shell) exec bash ;;
    clean) cmd_clean ;;
    *) die "unknown command '$command' (see --help)" ;;
esac
