#!/usr/bin/env bash
# Live development of wild-shell: opens Phoc as a window on your desktop with
# wild-shell running inside it. Saving a QML file in packages/wild-shell/qml
# reloads the shell within a second; C++ changes need a rerun (incremental).
#
#   tools/dev-shell.sh            440 x 956 at scale 1
#   tools/dev-shell.sh 720x1560 2 another size and scale
#
# Needs a desktop session with Wayland (WSLg on Windows 11 has one). No
# image, VM or boot involved; battery, Wi-Fi and modem show as absent. The
# PIN is 123456.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIZE="${1:-440x956}"
SCALE="${2:-1}"
IMAGE=wildos-mobile-dev

engine=podman
command -v podman >/dev/null || engine=docker

if ! "$engine" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "==> building the dev container (once)" >&2
    "$engine" build -t "$IMAGE" -f "$REPO_ROOT/tools/container/Containerfile.dev" "$REPO_ROOT/tools/container"
fi

# WSLg keeps the desktop's Wayland socket here; elsewhere use XDG_RUNTIME_DIR.
if [ -S /mnt/wslg/runtime-dir/wayland-0 ]; then
    host_runtime=/mnt/wslg/runtime-dir
    host_socket=wayland-0
else
    host_runtime="${XDG_RUNTIME_DIR:?no XDG_RUNTIME_DIR}"
    host_socket="${WAYLAND_DISPLAY:-wayland-0}"
fi

exec "$engine" run --rm -i \
    -v "$REPO_ROOT:/src" -w /src \
    -v "$host_runtime:/run/host-wayland" \
    -e HOST_WAYLAND="/run/host-wayland/$host_socket" \
    -e DEV_SIZE="$SIZE" -e DEV_SCALE="$SCALE" \
    "$IMAGE" tools/dev-shell-inner.sh
