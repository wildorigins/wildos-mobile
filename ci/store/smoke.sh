#!/usr/bin/env bash
# Installs apps from a published channel in a running emulator, as a phone
# would, and checks each one in its sandbox: that it is refused nothing it
# needs, given nothing it did not ask for, and that it starts and stays up.
#
#   ci/store/smoke.sh ROOT.pub GUEST_URL CHANNEL APP_ID...
#
# GUEST_URL is the repository as the guest reaches it (QEMU's host is
# 10.0.2.2). The emulator is WILDOS_EMU_NAME's; it must be running.
set -euo pipefail
cd "$(dirname "$0")/../.."

root="$1" url="$2" channel="$3"
shift 3

# Runs a command as the phone's user and returns its exit status, which
# the guest prints itself (tools/emu.py reports the status of an echo).
guest() {
    local out rc
    out="$(tools/emu.sh user "export LANG=C.UTF-8; { $1
}; echo SMOKE-RC=\$?")"
    rc="$(printf '%s\n' "$out" | sed -n 's/^SMOKE-RC=//p' | tail -1)"
    printf '%s\n' "$out" | grep -v '^SMOKE-RC=' || true
    return "${rc:-1}"
}

# Same file name as the development image's entry, so it replaces it.
tools/emu.sh sh "mkdir -p /etc/wild-apps/repos.d /etc/wild-apps/keys
cat > /etc/wild-apps/keys/smoke-root.pub <<'EOF'
$(cat "$root")
EOF
printf '[Repo]\nTitle=Wild OS (smoke test)\nUrl=$url\nChannel=$channel\nRoot=../keys/smoke-root.pub\nOfficial=true\n' \
    > /etc/wild-apps/repos.d/wildos-dev.conf" >/dev/null

guest "wild-apps refresh" || { echo "FAIL: the guest cannot read the $channel channel"; exit 1; }
fails=0
for id in "$@"; do
    echo "== $id"
    if ! guest "wild-apps install $id"; then
        echo "FAIL: $id did not install"; fails=$((fails + 1)); continue
    fi
    # Inside the sandbox: its own home, its files read only, the network
    # only when the manifest asks for it.
    if ! guest "m=\$HOME/.local/share/wildos/apps/$id/current/manifest.json
        exe=\$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[\"exec\"])' \$m)
        net=\$(python3 -c 'import json,sys; print(\"network\" in json.load(open(sys.argv[1])).get(\"permissions\", []))' \$m)
        wild-apps run $id -- sh -c 'set -e
            test -x /app/files/'\$exe'
            if touch /app/files/x 2>/dev/null; then echo files are writable; exit 1; fi
            test ! -e /home/wild/.ssh
            touch \$HOME/.smoke && rm \$HOME/.smoke
            tail -n +3 /proc/net/dev | cut -d: -f1 | tr -d \" \"' > /tmp/smoke-net || exit 1
        if [ \$net = False ] && [ \"\$(cat /tmp/smoke-net | tr -d '\n')\" != lo ]; then
            echo \"network visible without the permission: \$(cat /tmp/smoke-net)\"; exit 1
        fi"; then
        echo "FAIL: $id sandbox check"; fails=$((fails + 1)); continue
    fi
    # It starts and is still running five seconds later.
    if guest "wild-apps run $id >/tmp/smoke-$id.log 2>&1 & pid=\$!; sleep 5
        if kill -0 \$pid 2>/dev/null; then kill \$pid; wait \$pid 2>/dev/null; true; else cat /tmp/smoke-$id.log; false; fi"; then
        echo "ok: $id installs, is confined and runs"
    else
        echo "FAIL: $id exited at start"; fails=$((fails + 1))
    fi
done
[ "$fails" = 0 ] || { echo "smoke: $fails failed"; exit 1; }
