#!/bin/sh
# Installs a system extension's packages into a copy of a release's system
# and collects what that adds under /usr into /var/tmp/wildos-ext/NAME
# (image/extension.yaml). Fails when the install would change the system
# itself: a package upgraded or removed, or a file of the system's own
# changed or deleted, since the extension is laid over that system as it
# is and cannot change it.
#   extension-install.sh NAME
set -e
export DEBIAN_FRONTEND=noninteractive
name="$1"
list="/var/tmp/wildos-ext-lists/$name.list"
out="/var/tmp/wildos-ext/$name"
state="/var/tmp/wildos-ext-state"
mkdir -p "$state"

python3 /var/tmp/wildos-ext-lists/collect.py snapshot "$state/before.json"

debs=""
# shellcheck disable=SC2013 # one package name per line, comments cut
for p in $(sed 's/#.*//' "$list"); do
    f=""
    for d in /var/cache/wildos-ext-debs/"${p}"_*.deb; do
        [ -f "$d" ] && f="$d"
    done
    [ -n "$f" ] || { echo "extension $name: no package $p in the build's debs" >&2; exit 1; }
    debs="$debs $f"
done

apt-get update -q
# shellcheck disable=SC2086
apt-get install -s --no-install-recommends $debs > "$state/plan.txt"
if grep -E '^(Inst [^ ]+ \[|Remv |Purg )' "$state/plan.txt"; then
    echo "extension $name: installing it would upgrade or remove part of the system (above)" >&2
    exit 1
fi
# shellcheck disable=SC2086
apt-get install -y --no-install-recommends $debs

python3 /var/tmp/wildos-ext-lists/collect.py collect "$state/before.json" "$out" "$name"
