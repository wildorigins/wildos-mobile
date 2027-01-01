#!/usr/bin/env bash
# Installs the .deb files in a folder (default build/deploy/now) into a
# running emulator and
# restarts it on them. Used by tools/emu.sh deploy; run it directly to put
# already built packages into a guest:
#   tools/emu-install-debs.sh [CONTAINER [DIR]]
# The guest downloads them from a one-off web server in the emulator's
# container (10.0.2.2 from inside QEMU): the serial console is far too slow
# for packages.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="${1:-${WILDOS_EMU_NAME:-wildos-emu}}"
engine="${WILDOS_ENGINE:-}"
if [ -z "$engine" ]; then
    if command -v podman >/dev/null; then engine=podman; else engine=docker; fi
fi

DIR="$(cd "${2:-$REPO_ROOT/build/deploy/now}" && pwd)"
REL="${DIR#"$REPO_ROOT"/}"
cd "$DIR"
files=(*.deb)
[ -e "${files[0]}" ] || { echo "emu-install-debs.sh: nothing in $REL" >&2; exit 1; }

"$engine" exec -d "$NAME" sh -c "cd /src/$REL && exec timeout 300 python3 -m http.server 8767 >/dev/null 2>&1"
trap '"$engine" exec "$NAME" pkill -f "http.server 8767" >/dev/null 2>&1 || true' EXIT
sleep 1

fetch='import sys, urllib.request
for f in sys.argv[1:]:
    urllib.request.urlretrieve("http://10.0.2.2:8767/" + f, f)'
cmd="rm -rf /var/tmp/wild-deploy && mkdir -p /var/tmp/wild-deploy && cd /var/tmp/wild-deploy"
# Qt judges its compiled QML cache by file dates, and a rebuild at the same
# package version keeps the same dates (D61): clear the cache so the new QML
# is what runs.
# apt, not dpkg -i: a package that gained a dependency since the image was
# built would otherwise be left unconfigured, and a later apt -f removes it
# (QA Q3). The package lists are refreshed only when the first try fails.
# --reinstall, as a second deploy at the same version is a new build that
# apt would otherwise call installed already.
inst="apt-get install --reinstall -y -q --no-install-recommends $(printf './%s ' "${files[@]}")"
cmd+=" && python3 -c '$fetch' ${files[*]}"
cmd+=" && { DEBIAN_FRONTEND=noninteractive $inst >/dev/null 2>&1 || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive $inst >/dev/null; }; }"
cmd+=" && rm -rf /home/*/.cache/*/qmlcache /root/.cache/*/qmlcache && echo DEPLOYED"
out="$("$engine" exec -i "$NAME" python3 tools/emu.py sh "$cmd" 2>&1 || true)"
echo "$out" | tail -5
echo "$out" | grep -q DEPLOYED || { echo "emu-install-debs.sh: install in the guest failed" >&2; exit 1; }

"$engine" exec -i "$NAME" python3 tools/emu.py reboot
sleep 5
"$engine" exec -i "$NAME" python3 tools/emu.py wait --timeout 240
