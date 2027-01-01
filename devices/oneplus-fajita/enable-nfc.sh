#!/bin/sh
# NFC tags on the 6T: the kernel's nxp-nci drives the PN553, neard (our
# build of Debian sid's, packages/neard) runs it, and wildos-nfc in the
# session polls only while the phone is unlocked with the screen on. Both
# must be in the image, built into the same debs directory as the rest
# (tools/build.sh -d oneplus-fajita packages -- neard wildos-nfc). Without
# them Settings' NFC switch would do nothing, so the build stops instead.
set -e
missing=""
for p in neard wildos-nfc; do
    dpkg-query -W -f '${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || missing="$missing $p"
done
if [ -n "$missing" ]; then
    echo "NFC packages missing from the image:$missing" >&2
    echo "build them: tools/build.sh -d oneplus-fajita packages -- neard wildos-nfc" >&2
    exit 1
fi
test -s /etc/neard/main.conf
systemctl enable neard.service
# Its postinst enables the session unit too (dh_installsystemduser), but
# skips it when DPKG_ROOT is set, so it is done here as well.
systemctl --global enable wildos-nfc.service
