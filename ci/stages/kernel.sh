#!/usr/bin/env bash
# Rebuilds every kernel family we build. When Mobian has uploaded a newer
# kernel, the pin moves to it first in this checkout, so the run proves the
# new version builds with our fragments; kernel/<family>/kernel.conf then
# shows the one-line change to commit.
set -euo pipefail
cd "$(dirname "$0")/../.."

for conf in kernel/*/kernel.conf; do
    family="$(basename "$(dirname "$conf")")"
    status=0
    tools/kernel.sh -f "$family" check-update || status=$?
    case "$status" in
        0) ;;
        3) tools/kernel.sh -f "$family" bump
           git -c safe.directory='*' --no-pager diff -- "$conf" || true ;;
        *) exit "$status" ;;
    esac
    tools/kernel.sh -f "$family" build
done
