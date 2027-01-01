#!/usr/bin/env bash
# Publishes the Wild OS app store: builds every app from source twice,
# runs its tests, signs it, publishes it to the staging channel, checks the
# upload as a phone would, installs and runs each app in the emulator, and
# with --promote moves the result to the stable channel. See
# docs/store-hosting.md.
#
#   ci/stages/store.sh [--promote] [APPDIR...]     (default: every apps/*/)
#
#   WILDOS_STORE_REMOTE      where the store is hosted (ci/store/upload.sh);
#                            default dir:build/store-host
#   WILDOS_STORE_SITE        local working copy (default build/store-site)
#   WILDOS_STORE_KEY         the online signing key, a file or pkcs11: URI
#   WILDOS_STORE_CERT        the root's certificate for that key
#   WILDOS_STORE_ROOT        the root public key phones pin
#                            (all three default to development keys in
#                            build/keys/apps, made on first use)
#   WILDOS_STORE_PUBLIC_URL  the store's address, to check the upload over
#                            HTTP as a phone would (optional)
#   WILDOS_STORE_GUEST_URL   the store's address as the emulator sees it;
#                            setting it turns on the emulator smoke test
#   WILDOS_EMU_NAME, WILDOS_EMU_IMAGE  the emulator for the smoke test; one
#                            is started (and stopped) if none is running
set -euo pipefail
cd "$(dirname "$0")/../.."

promote=0
apps=()
for a in "$@"; do
    case "$a" in
        --promote) promote=1 ;;
        *) apps+=("$a") ;;
    esac
done
if [ ${#apps[@]} = 0 ]; then
    for d in apps/*/; do [ -f "$d/wildapp.json" ] && apps+=("${d%/}"); done
fi

export WILDOS_STORE_REMOTE="${WILDOS_STORE_REMOTE:-dir:build/store-host}"
site="${WILDOS_STORE_SITE:-build/store-site}"
stage="build/store-stage"
keys=build/keys/apps
key="${WILDOS_STORE_KEY:-$keys/signing-1.key}"
cert="${WILDOS_STORE_CERT:-$keys/signing-1.cert}"
root="${WILDOS_STORE_ROOT:-$keys/root.pub}"
engine="${WILDOS_ENGINE:-docker}"
build_image="${WILDOS_STORE_BUILD_IMAGE:-wildos-mobile-build:dev}"
times="build/store-publish-times.txt"
: > "$times"

step() {
    local name="$1" t0 t1
    shift
    echo
    echo "=== store: $name"
    t0=$(date +%s.%N)
    "$@"
    cd "$repo"
    t1=$(date +%s.%N)
    awk -v n="$name" -v a="$t0" -v b="$t1" 'BEGIN { printf "%-28s %6.1f s\n", n, b - a }' | tee -a "$times"
}

# The signing and checking steps need only Python and OpenSSL 3; building
# needs cmake and Qt 6, which the build container gets on demand.
# A container writing to a Windows checkout under WSL can leave this
# shell's working directory stale, so every step starts from the path.
repo="$PWD"
tool() { cd "$repo" && python3 "$repo/tools/wild-app-repo" "$@"; }
build_apps() {
    if command -v cmake >/dev/null && [ -d /usr/lib/"$(uname -m)"-linux-gnu/cmake/Qt6Quick ]; then
        tool build --out "$stage" --badges apps/badges.json "${apps[@]}"
    else
        # Each app may list what else it needs to build, one Debian package
        # per line, in a build-depends file beside its wildapp.json.
        local extra="" a
        for a in "${apps[@]}"; do
            [ -f "$a/build-depends" ] && extra+=" $(sed 's/#.*//' "$a/build-depends" | tr '\n' ' ')"
            # The source archive beside each bundle vendors Rust crates at
            # the versions Cargo.lock pins (tools/wild-app-repo, D102).
            if find "$a" -name Cargo.lock -not -path '*/target/*' | grep -q .; then
                extra+=" cargo"
            fi
        done
        "$engine" run --rm -e "EXTRA_DEPS=$extra" -v "$PWD:/src" -w /src "$build_image" bash -c '
            set -e
            if ! command -v cmake >/dev/null || [ ! -d /usr/lib/x86_64-linux-gnu/cmake/Qt6Quick ] \
                    || [ -n "${EXTRA_DEPS// /}" ]; then
                apt-get update -qq
                # shellcheck disable=SC2086
                apt-get install -y -q --no-install-recommends cmake g++ qt6-base-dev qt6-declarative-dev $EXTRA_DEPS \
                    >/tmp/deps.log 2>&1 || { tail -20 /tmp/deps.log; exit 1; }
            fi
            python3 tools/wild-app-repo build --out "$0" --badges apps/badges.json "$@"' "$stage" "${apps[@]}"
    fi
}

if [ ! -f "$key" ] && [ -z "${WILDOS_STORE_KEY:-}" ]; then
    tool keygen "$keys"
fi

rm -rf "$stage"
step "fetch catalogue state" ci/store/upload.sh pull "$site"
step "build twice and test" build_apps
step "sign, publish staging" tool publish --site "$site" --channel staging --key "$key" --cert "$cert" "$stage"
step "check staging locally" tool verify --root "$root" --channel staging --bundles "$site"
step "upload staging" ci/store/upload.sh push "$site"
if [ -n "${WILDOS_STORE_PUBLIC_URL:-}" ]; then
    step "check staging as a phone" tool verify --root "$root" --channel staging --bundles "$WILDOS_STORE_PUBLIC_URL"
fi

if [ -n "${WILDOS_STORE_GUEST_URL:-}" ]; then
    export WILDOS_EMU_NAME="${WILDOS_EMU_NAME:-ci-store}"
    if ! "$engine" container inspect "$WILDOS_EMU_NAME" >/dev/null 2>&1; then
        tools/emu.sh start --headless
        trap 'tools/emu.sh stop' EXIT
        tools/emu.sh wait
    fi
    ids=()
    for a in "${apps[@]}"; do ids+=("$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$a/wildapp.json")"); done
    step "emulator smoke test" ci/store/smoke.sh "$root" "$WILDOS_STORE_GUEST_URL" staging "${ids[@]}"
fi

if [ "$promote" = 1 ]; then
    step "promote to stable" tool promote --site "$site" --from staging --to stable --key "$key" --cert "$cert"
    step "upload stable" ci/store/upload.sh push "$site"
    if [ -n "${WILDOS_STORE_PUBLIC_URL:-}" ]; then
        step "check stable as a phone" tool verify --root "$root" --channel stable "$WILDOS_STORE_PUBLIC_URL"
    fi
fi

echo
echo "=== store published ($(awk '{s += $(NF-1)} END {printf "%.1f", s}' "$times") s in all)"
cat "$times"
