#!/usr/bin/env bash
# Moves an app repository (tools/wild-app-repo's site directory) to and from
# wherever it is hosted. The host is a setting, not code: any static host
# or S3-compatible bucket works (docs/store-hosting.md).
#
#   ci/store/upload.sh push SITE    upload, catalogue last
#   ci/store/upload.sh pull SITE    fetch what publishing needs (indexes,
#                                   keys, shards; never the bundles)
#
# WILDOS_STORE_REMOTE says where:
#   dir:/srv/apps                a directory (a web server's root, a mount)
#   rclone:REMOTE:bucket/prefix  any rclone remote (R2, Bunny Storage over
#                                FTP, B2, S3, SFTP, WebDAV ...); configure it
#                                with rclone config or RCLONE_CONFIG_* vars
#   s3:bucket/prefix             an S3-compatible API from env vars:
#                                WILDOS_S3_ENDPOINT, AWS_ACCESS_KEY_ID,
#                                AWS_SECRET_ACCESS_KEY, WILDOS_S3_REGION
#
# rclone runs from PATH, or from the rclone/rclone container image when it
# is not installed (WILDOS_RCLONE_IMAGE). WILDOS_STORE_PURGE_CMD, if set,
# runs after the catalogue is swapped in (a CDN cache purge).
set -euo pipefail

verb="${1:-}"
site="${2:-}"
[ -n "$verb" ] && [ -n "$site" ] || { sed -n '2,24p' "$0"; exit 2; }
remote="${WILDOS_STORE_REMOTE:?set WILDOS_STORE_REMOTE (see ci/store/upload.sh)}"
site="$(cd "$site" 2>/dev/null && pwd || { mkdir -p "$site" && cd "$site" && pwd; })"

# Immutable objects are cached for a year; the catalogue for a minute, so
# a new one reaches phones quickly through any CDN.
immutable="Cache-Control: public, max-age=31536000, immutable"
mutable="Cache-Control: public, max-age=60"

rclone_cmd() {
    if command -v rclone >/dev/null; then
        rclone "$@"
    else
        local engine="${WILDOS_ENGINE:-docker}"
        local env_args=()
        while IFS='=' read -r k _; do env_args+=(-e "$k"); done < <(env | grep -E '^(RCLONE_|AWS_)' || true)
        "$engine" run --rm --network "${WILDOS_RCLONE_NETWORK:-host}" "${env_args[@]}" \
            -v "$site:$site" "${WILDOS_RCLONE_IMAGE:-rclone/rclone:latest}" "$@"
    fi
}

case "$remote" in
    dir:*) target="${remote#dir:}" ;;
    rclone:*) target="${remote#rclone:}" ;;
    s3:*)
        : "${WILDOS_S3_ENDPOINT:?set WILDOS_S3_ENDPOINT for an s3: remote}"
        # rclone's on-the-fly remote: no config file, keys from the environment.
        target=":s3,provider=Other,env_auth=true,endpoint='${WILDOS_S3_ENDPOINT}',region='${WILDOS_S3_REGION:-auto}',no_check_bucket=true:${remote#s3:}" ;;
    *) echo "upload.sh: unknown remote $remote" >&2; exit 2 ;;
esac

copy() { # FROM TO [rclone flags...]
    local from="$1" to="$2"; shift 2
    if [ "${remote%%:*}" = dir ]; then
        mkdir -p "$to"
        # cp -n: an object already published is never overwritten.
        if [[ " $* " == *" --immutable "* ]]; then cp -rn "$from/." "$to/"; else cp -r "$from/." "$to/"; fi
    else
        rclone_cmd copy "$from" "$to" --fast-list --checksum "$@"
    fi
}

case "$verb" in
    push)
        # 1. Everything content-addressed or versioned. --immutable makes the
        #    upload fail instead of replacing a published object.
        for d in bundles shards icons screenshots; do
            [ -d "$site/$d" ] || continue
            copy "$site/$d" "$target/$d" --immutable --header-upload "$immutable"
        done
        for ch in "$site"/channels/*/; do
            ch="$(basename "$ch")"
            [ -d "$site/channels/$ch/history" ] && copy "$site/channels/$ch/history" "$target/channels/$ch/history" \
                --immutable --header-upload "$immutable"
        done
        # 2. Revocations before the index that may rely on them.
        if [ -f "$site/keys/revocations.json" ]; then
            if [ "${remote%%:*}" = dir ]; then
                mkdir -p "$target/keys" && cp "$site/keys/revocations.json" "$target/keys/.revocations.json.new" \
                    && mv "$target/keys/.revocations.json.new" "$target/keys/revocations.json"
            else
                rclone_cmd copyto "$site/keys/revocations.json" "$target/keys/revocations.json" \
                    --header-upload "$mutable" --header-upload "Content-Type: application/json"
            fi
        fi
        # 3. Each channel's index: one object, one write. Readers see the old
        #    catalogue or the new one, and everything the new one names is
        #    already there.
        for idx in "$site"/channels/*/index.json; do
            [ -f "$idx" ] || continue
            ch="$(basename "$(dirname "$idx")")"
            if [ "${remote%%:*}" = dir ]; then
                mkdir -p "$target/channels/$ch"
                cp "$idx" "$target/channels/$ch/.index.json.new"
                mv "$target/channels/$ch/.index.json.new" "$target/channels/$ch/index.json"
            else
                rclone_cmd copyto "$idx" "$target/channels/$ch/index.json" \
                    --header-upload "$mutable" --header-upload "Content-Type: application/json"
            fi
            echo "upload.sh: $ch catalogue is live"
        done
        if [ -n "${WILDOS_STORE_PURGE_CMD:-}" ]; then
            sh -c "$WILDOS_STORE_PURGE_CMD"
        fi ;;
    pull)
        for d in channels keys shards; do
            if [ "${remote%%:*}" = dir ]; then
                [ -d "$target/$d" ] && copy "$target/$d" "$site/$d"
            else
                rclone_cmd copy "$target/$d" "$site/$d" --fast-list || true
            fi
        done
        echo "upload.sh: pulled the catalogue state into $site" ;;
    *) echo "usage: ci/store/upload.sh push|pull SITE" >&2; exit 2 ;;
esac
