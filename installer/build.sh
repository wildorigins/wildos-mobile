#!/usr/bin/env bash
# Assembles the web installer: one page for every supported phone, and its
# config.js with the release public key built in and, per phone, where the
# release is and what to call it. By default each release is a copy of its
# factory bundle under release/<device>/.
#
#   installer/build.sh <out-dir> <factory-bundle-dir>...
#
# Each bundle's manifest names its phone. With WILDOS_INSTALLER_BASE set to
# an https:// directory, the releases are not copied: a phone's release is
# BASE/<device>/install/<version>/, the published copy on dl.wildos.io,
# which allows the page's origin by CORS.
#
# The key is update-signing.pem in WILDOS_UPDATE_KEYS, the same setting
# tools/build.sh signs the release with: build/keys (development, the
# default) or build/release-keys for an installer that goes on the web.
# Serve <out-dir> over HTTPS, or from localhost for testing:
# WebUSB only works in a secure context.
set -euo pipefail

out=${1:?usage: installer/build.sh <out-dir> <factory-bundle-dir>...}
shift
[ $# -gt 0 ] || { echo "usage: installer/build.sh <out-dir> <factory-bundle-dir>..." >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
cert=$repo/${WILDOS_UPDATE_KEYS:-build/keys}/update-signing.pem
base=${WILDOS_INSTALLER_BASE:-}

mkdir -p "$out/vendor" "$out/fonts"
cp "$here/index.html" "$here/install.css" "$here/install.js" "$here/sha256.js" "$out/"
# The page asks for install.js by its own hash, so a browser holding an
# older copy for a week still loads the fixed one.
v=$(sha256sum "$here/install.js" | cut -c1-10)
sed -i "s|src=\"install.js\"|src=\"install.js?v=$v\"|" "$out/index.html"
cp "$here/vendor/"* "$out/vendor/"
cp "$here/fonts/"*.woff2 "$out/fonts/"

key=$(openssl x509 -in "$cert" -pubkey -noout | openssl pkey -pubin -outform DER | base64 -w0)
phones=
for bundle in "$@"; do
    bundle=${bundle%/}
    read -r device product version check < <(python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))
print(m["device"], m["product"], m["version"], str(["helper"] in m["steps"]).lower())
' "$bundle/manifest.json")
    case $device in
        oneplus-fajita) phone="OnePlus 6T" codename=fajita fbkey="Volume up" ;;
        google-oriole) phone="Pixel 6" codename=oriole fbkey="Volume down" ;;
        google-blueline) phone="Pixel 3" codename=blueline fbkey="Volume down" ;;
        *) echo "installer/build.sh: no words for $device" >&2; exit 1 ;;
    esac
    package=
    [ -f "$bundle.zip" ] && package=$(basename "$bundle.zip")
    if [ -n "$base" ]; then
        release=${base%/}/$device/install/$version/
    else
        release=release/$device/
        rm -rf "${out:?}/release/$device"
        mkdir -p "$out/release/$device"
        cp "$bundle"/manifest.json "$bundle"/manifest.json.sig "$bundle"/*.img "$out/release/$device/"
        [ -z "$package" ] || cp "$bundle.zip" "$out/release/$device/"
    fi
    phones+="    '$device': { phone: '$phone', codename: '$codename', product: '$product', key: '$fbkey', firmwareCheck: $check, release: '$release', package: '$package' },
"
done

cat > "$out/config.js" <<EOF
// Written by installer/build.sh. The release public key (SPKI, P-256) the
// page checks every manifest against, and per phone where its release is.
window.WILD_INSTALLER = {
  key: '$key',
  phones: {
$phones  },
};
EOF
echo "installer in $out"
