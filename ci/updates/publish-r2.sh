#!/usr/bin/env bash
# Publishes a system release to the update server: Cloudflare R2 behind
# dl.wildos.io, one directory per device under mobile/ (docs/updates.md,
# "The update server"), the address DEVICE_UPDATE_SERVER bakes into images.
#
#   ci/updates/publish-r2.sh DEVICE RELEASE_DIR NOTES
#
# NOTES is a file with one release note per line, or the note itself.
#
# The local mirror (build/updates-site/DEVICE by default, WILDOS_UPDATES_SITE)
# is the source of truth: tools/wild-release publish adds the release to it
# and signs a new index with the release keys, then the mirror is uploaded,
# bundles first and the index last, so a phone never sees an index naming a
# bundle that is not there yet.
#
# Settings come from the environment or from ~/.secrets/cloudflare.env
# (WILDOS_UPDATES_R2_ENV), never committed:
#   R2_ENDPOINT, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY
#   WILDOS_UPDATES_BUCKET   default wildos-releases
#   WILDOS_UPDATE_KEYS      the release keys, a directory under the repo
#                           (default build/release-keys); the development
#                           keys in build/keys are refused
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
device="${1:-}" release="${2:-}" notes="${3:-}"
[ -n "$device" ] && [ -d "$release" ] && [ -n "$notes" ] || { sed -n '2,20p' "$0"; exit 2; }

conf="${WILDOS_UPDATES_R2_ENV:-$HOME/.secrets/cloudflare.env}"
if [ -r "$conf" ]; then
    set -a
    # shellcheck source=/dev/null
    . "$conf"
    set +a
fi
: "${R2_ENDPOINT:?set R2_ENDPOINT}"
: "${R2_ACCESS_KEY_ID:?set R2_ACCESS_KEY_ID}"
: "${R2_SECRET_ACCESS_KEY:?set R2_SECRET_ACCESS_KEY}"
bucket="${WILDOS_UPDATES_BUCKET:-wildos-releases}"
keys="${WILDOS_UPDATE_KEYS:-build/release-keys}"
case "$keys" in
    build/keys|*/build/keys) echo "publish-r2.sh: the development keys never sign a published release" >&2; exit 1 ;;
esac
[ -f "$REPO_ROOT/$keys/update-signing.key" ] || { echo "publish-r2.sh: no signing key in $keys" >&2; exit 1; }

site="${WILDOS_UPDATES_SITE:-$REPO_ROOT/build/updates-site}"
mkdir -p "$site/$device"
release="$(cd "$release" && pwd)"

# The release must be signed by the keys phones trust: the image's keyring
# is the CA that certified this signing key.
openssl verify -CAfile "$REPO_ROOT/$keys/update-ca.pem" "$REPO_ROOT/$keys/update-signing.pem" >/dev/null

note_args=()
if [ -f "$notes" ]; then
    while IFS= read -r line; do
        [ -n "$line" ] && note_args+=(--notes "$line")
    done < "$notes"
else
    note_args=(--notes "$notes")
fi
(cd "$REPO_ROOT" && python3 tools/wild-release publish --repo "$site/$device" --release "$release" \
    "${note_args[@]}" --keys "$keys")

rclone_cmd() {
    if command -v rclone >/dev/null; then
        rclone "$@"
    else
        docker run --rm --network host -e RCLONE_S3_ACCESS_KEY_ID -e RCLONE_S3_SECRET_ACCESS_KEY \
            -v "$site:$site" "${WILDOS_RCLONE_IMAGE:-rclone/rclone:latest}" "$@"
    fi
}
export RCLONE_S3_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" RCLONE_S3_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
target=":s3,provider=Cloudflare,endpoint='$R2_ENDPOINT',region=auto,no_check_bucket=true:$bucket/mobile/$device"

# Bundles and their metadata never change once published: cached for a year,
# and an existing object is never replaced (--ignore-existing).
rclone_cmd copy "$site/$device" "$target" --exclude "index.json*" --ignore-existing \
    --header-upload "Cache-Control: public, max-age=31536000, immutable" --s3-chunk-size 64M -v
# The index, then its signature, each a single atomic object.
for f in index.json index.json.p7s; do
    rclone_cmd copyto "$site/$device/$f" "$target/$f" --header-upload "Cache-Control: public, max-age=60" -v
done

url="https://dl.wildos.io/mobile/$device"
curl -fsS "$url/index.json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("live:", [r.get("version") for r in d.get("releases", [])][-3:])'
