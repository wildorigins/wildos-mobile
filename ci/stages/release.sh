#!/usr/bin/env bash
# Builds a release of the emulator image, runs the emulator tests against
# it, and only if they pass publishes it to the update directory
# (docs/updates.md, docs/releasing.md). Releases go out as and when; this
# runs when someone asks for one, not on a schedule.
#
#   WILDOS_VERSION        the release version (default: the UTC time)
#   WILDOS_UPDATE_REPO    the update directory, under the repo
#                         (default: build/update-server/qemu-x86)
#   WILDOS_RELEASE_NOTES  a file with the release notes, one per line
#
# The development keys in build/keys sign it. A release for phones is
# signed by a person with the release key, never by CI (docs/updates.md).
set -euo pipefail
cd "$(dirname "$0")/../.."

device=qemu-x86
version="${WILDOS_VERSION:-$(date -u +%Y.%m.%d.%H%M)}"
out="build/release-$device"
repo="${WILDOS_UPDATE_REPO:-build/update-server/$device}"
emu=(env WILDOS_EMU_NAME=ci-release "WILDOS_EMU_IMAGE=$out/wildos-mobile-$device.img" tools/emu.sh)

tools/build.sh -d "$device" -o "$out" --version "$version" packages image

"${emu[@]}" start --headless
trap '"${emu[@]}" stop' EXIT
"${emu[@]}" wait
"${emu[@]}" test

notes=()
if [ -n "${WILDOS_RELEASE_NOTES:-}" ]; then
    while IFS= read -r line; do
        [ -n "$line" ] && notes+=(--notes "$line")
    done < "$WILDOS_RELEASE_NOTES"
fi
tools/build.sh release -- publish --repo "$repo" --release "$out/release/$version" "${notes[@]}"
echo "published $version to $repo"
