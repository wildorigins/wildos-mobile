#!/usr/bin/env bash
# The Wild OS emulator: the real image in QEMU with KVM, in a window you can
# use, with remote control for scripts. See tools/emu.py for every command.
#
#   tools/emu.sh start [--headless] [--persist] [-d DEVICE]
#   tools/emu.sh wait | status | reboot | stop
#   tools/emu.sh tap X Y | swipe X1 Y1 X2 Y2 | type TEXT | key NAME...
#   tools/emu.sh shot FILE.png | unlock | sh 'CMD' | user 'CMD'
#   tools/emu.sh test                 runs tests/emu/*.py against the guest
#   tools/emu.sh qml                  runs the guest's shell on the repo's QML
#   tools/emu.sh deploy PACKAGE...    builds packages and installs them in the guest
#
# Run from WSL2 or Linux in the repo. Screenshots must be saved under the
# repo (it is the only directory the container shares).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# WILDOS_EMU_NAME lets several emulators run side by side (one per agent or task).
NAME="${WILDOS_EMU_NAME:-wildos-emu}"
CONTAINER_IMAGE="${WILDOS_CONTAINER_IMAGE:-wildos-mobile-build:dev}"
engine="${WILDOS_ENGINE:-}"
if [ -z "$engine" ]; then
    if command -v podman >/dev/null; then engine=podman; else engine=docker; fi
fi

die() { echo "emu.sh: $*" >&2; exit 1; }

start() {
    local device=qemu-x86 serve_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -d) device="$2"; shift 2 ;;
            --headless|--persist) serve_args+=("$1"); shift ;;
            *) die "unknown start option '$1'" ;;
        esac
    done
    # shellcheck source=/dev/null
    . "$REPO_ROOT/devices/$device/device.conf"
    # WILDOS_EMU_IMAGE boots another build, such as an integration image.
    local image="${WILDOS_EMU_IMAGE:-build/wildos-mobile-$device.img}"
    [ -f "$REPO_ROOT/$image" ] || die "$image missing; run: tools/build.sh -d $device packages image"
    [ -e /dev/kvm ] || [ "$DEVICE_ARCH" != amd64 ] || echo "emu.sh: no /dev/kvm, this will be slow" >&2

    "$engine" rm -f "$NAME" >/dev/null 2>&1 || true
    local args=(run -d --name "$NAME" -v "$REPO_ROOT:/src" -w /src -e WILDOS_IN_CONTAINER=1
                -e "WILDOS_EMU_MEM=${WILDOS_EMU_MEM:-4G}")
    [ -e /dev/kvm ] && args+=(--device /dev/kvm)
    [ "$engine" = podman ] && args+=(--security-opt label=disable)
    if [[ " ${serve_args[*]} " != *" --headless "* ]]; then
        local xsock=/tmp/.X11-unix
        [ -d /mnt/wslg/.X11-unix ] && xsock=/mnt/wslg/.X11-unix
        [ -n "${DISPLAY:-}" ] || die "no DISPLAY; use --headless or run from a desktop session"
        args+=(-v "$xsock:/tmp/.X11-unix" -e "DISPLAY=$DISPLAY")
    fi
    "$engine" "${args[@]}" "$CONTAINER_IMAGE" \
        python3 -u tools/emu.py serve --image "$image" --arch "$DEVICE_ARCH" \
        --screen "$DEVICE_SCREEN" --pin "$DEVICE_DEV_PIN" "${serve_args[@]}" >/dev/null
    echo "emu.sh: booting $device (tools/emu.sh wait blocks until it is ready; logs: $engine logs $NAME)"
}

[ $# -gt 0 ] || { sed -n '2,15p' "$0"; exit 1; }
cmd="$1"; shift
case "$cmd" in
    start) start "$@" ;;
    stop)
        "$engine" exec "$NAME" python3 tools/emu.py stop 2>/dev/null || true
        sleep 1
        "$engine" rm -f "$NAME" >/dev/null 2>&1 || true ;;
    logs) exec "$engine" logs "$NAME" ;;
    qml)
        # Runs the guest's shell on the repo's QML (packages/wild-shell/qml)
        # instead of the QML built into the image, then reboots the guest so
        # the session starts clean. About 40 seconds; no image build.
        "$engine" exec -i "$NAME" python3 tools/emu.py push packages/wild-shell/qml /usr/local/share/wild-shell-dev/WildShell
        "$engine" exec -i "$NAME" python3 tools/emu.py sh '
            dir=/usr/local/share/wild-shell-dev
            { echo "module WildShell"
              for f in $dir/WildShell/qml/*.qml; do
                n=$(basename "$f" .qml)
                case $n in Theme|Glyphs|Clock) echo "singleton $n 1.0 qml/$n.qml" ;; *) echo "$n 1.0 qml/$n.qml" ;; esac
              done; } > $dir/WildShell/qmldir
            chmod -R a+rX $dir
            mkdir -p /etc/systemd/user/org.wildos.Shell.service.d
            printf "[Service]\nEnvironment=WILD_SHELL_DEV_IMPORT=$dir\n" > /etc/systemd/user/org.wildos.Shell.service.d/dev-qml.conf'
        "$engine" exec -i "$NAME" python3 tools/emu.py reboot
        sleep 5
        exec "$engine" exec -i "$NAME" python3 tools/emu.py wait --timeout 240 ;;
    deploy)
        # Builds the named packages (directories under packages/) and installs
        # them into the running guest, then restarts it on them: the fast loop
        # for any change that is not to the base system. dpkg writes into the
        # development layer over the read-only /usr (docs/updates.md). A few minutes per
        # package instead of an image build. Changes last until stop.
        [ $# -gt 0 ] || die "usage: tools/emu.sh deploy PACKAGE..."
        "$engine" container inspect "$NAME" >/dev/null 2>&1 || die "not running; run: tools/emu.sh start"
        # Each emulator gets its own build folder, so packages that other
        # agents build at the same time never end up in this guest.
        out="$REPO_ROOT/build/deploy-$NAME"
        stamp="$(mktemp)"
        "$REPO_ROOT/tools/build.sh" -d "${WILDOS_EMU_DEVICE:-qemu-x86}" -o "$out" packages -- "$@"
        rm -rf "$out/now" && mkdir -p "$out/now"
        find "$out/debs" -name '*.deb' -newer "$stamp" -exec cp {} "$out/now/" \;
        rm -f "$stamp"
        [ -n "$(ls "$out/now")" ] || die "no packages were built"
        ls "$out/now"
        exec "$REPO_ROOT/tools/emu-install-debs.sh" "$NAME" "$out/now" ;;
    test)
        # Interaction tests against the running guest (tests/emu/*.py).
        rc=0
        for t in "$REPO_ROOT"/tests/emu/*.py; do
            [ "$(basename "$t")" = emulib.py ] && continue
            echo "== $(basename "$t")"
            "$engine" exec "$NAME" python3 "tests/emu/$(basename "$t")" || rc=1
        done
        exit $rc ;;
    *)
        "$engine" container inspect "$NAME" >/dev/null 2>&1 || die "not running; run: tools/emu.sh start"
        exec "$engine" exec -i "$NAME" python3 tools/emu.py "$cmd" "$@" ;;
esac
