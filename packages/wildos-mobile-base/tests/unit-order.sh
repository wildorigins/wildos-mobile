#!/bin/sh
# Every system unit this package enables starts at boot: none is part of
# an ordering cycle that systemd breaks by dropping its job (Battery Saver
# never applied on the 6T because of one). Enables the units the way the
# package does, next to the host's systemd units and power-profiles-daemon,
# then asks systemd-analyze for the boot transaction.
# WORKDIR=dir keeps the test root there; otherwise a temporary one is used.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
deb="$here/../debian"
root=${WORKDIR:-$(mktemp -d)}
[ -n "${WORKDIR:-}" ] || trap 'rm -rf "$root"' EXIT
mkdir -p "$root/usr/lib/systemd/system" "$root/etc/systemd/system"
cp -a /usr/lib/systemd/system/. "$root/usr/lib/systemd/system/"
cp "$here/power-profiles-daemon.service" "$root/usr/lib/systemd/system/"

ours=""
for f in "$deb"/wildos-mobile-base.*.service; do
    case "$f" in *.user.service) continue ;; esac
    name=${f##*/wildos-mobile-base.}
    cp "$f" "$root/usr/lib/systemd/system/$name"
    ours="$ours ${name%.service}"
done
for u in power-profiles-daemon $ours; do
    systemctl --root="$root" enable "$u.service" >/dev/null 2>&1
done

out=$(systemd-analyze verify --root="$root" graphical.target 2>&1 || true)
fail=0
for u in $ours; do
    if printf '%s\n' "$out" | grep -q "Job $u.service/start deleted to break ordering cycle"; then
        echo "not ok: $u.service is dropped at boot (ordering cycle)"
        printf '%s\n' "$out" | grep -F "$u.service" | head -5
        fail=1
    else
        echo "ok: $u.service"
    fi
done
[ "$fail" = 0 ] && echo "PASS no unit of this package is in an ordering cycle" && exit 0
echo "FAIL ordering cycle"
exit 1
