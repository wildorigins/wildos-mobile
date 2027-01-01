#!/usr/bin/env bash
# Publishes the Wild OS app store to Cloudflare R2, the same account that
# hosts the desktop's ISOs (dl.wildos.io). Apps live in their own bucket,
# behind their own address, with an upload token that can write only there.
#
#   ci/store/publish-r2.sh [--promote] [APPDIR...]
#
# Settings come from the environment, or from a file outside the repo
# (default ~/.config/wildos/store-r2.env, never committed):
#
#   R2_ENDPOINT               https://<account id>.r2.cloudflarestorage.com
#   R2_ACCESS_KEY_ID          an R2 API token's key, Object Read & Write,
#   R2_SECRET_ACCESS_KEY      limited to the apps bucket
#   WILDOS_APPS_BUCKET        the bucket (default wildos-apps)
#   WILDOS_APPS_URL           its public address (default https://apps.wildos.io)
#   WILDOS_STORE_KEY          the online signing key, its certificate and the
#   WILDOS_STORE_CERT         root public key phones pin; kept outside the
#   WILDOS_STORE_ROOT         repo (docs/store-hosting.md)
#
# In CI the same values are repository secrets, named as above, as the
# desktop's release step already does for R2.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
conf="${WILDOS_STORE_R2_ENV:-$HOME/.config/wildos/store-r2.env}"
# On Windows with WSL the file sits in the Windows profile, beside this checkout.
[ -r "$conf" ] || conf="$REPO_ROOT/../.config/wildos/store-r2.env"
if [ -r "$conf" ]; then
    set -a
    # shellcheck source=/dev/null
    . "$conf"
    set +a
fi

: "${R2_ENDPOINT:?set R2_ENDPOINT (see ci/store/publish-r2.sh)}"
: "${R2_ACCESS_KEY_ID:?set R2_ACCESS_KEY_ID}"
: "${R2_SECRET_ACCESS_KEY:?set R2_SECRET_ACCESS_KEY}"
: "${WILDOS_STORE_KEY:?set WILDOS_STORE_KEY: production apps are never signed with the development key}"
: "${WILDOS_STORE_CERT:?set WILDOS_STORE_CERT}"
: "${WILDOS_STORE_ROOT:?set WILDOS_STORE_ROOT}"

export WILDOS_STORE_REMOTE="s3:${WILDOS_APPS_BUCKET:-wildos-apps}"
export WILDOS_S3_ENDPOINT="$R2_ENDPOINT"
export WILDOS_S3_REGION=auto
export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
export WILDOS_STORE_PUBLIC_URL="${WILDOS_APPS_URL:-https://apps.wildos.io}"
export WILDOS_STORE_KEY WILDOS_STORE_CERT WILDOS_STORE_ROOT

exec "$REPO_ROOT/ci/stages/store.sh" "$@"
