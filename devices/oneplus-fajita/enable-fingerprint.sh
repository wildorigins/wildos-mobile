#!/bin/sh
# Fingerprint on the 6T (packages/wildos-fingerprint, wildos-fp-fajita):
# our packages must be in the image, built into the same debs directory as
# the rest (tools/build.sh -d oneplus-fajita packages -- libfprint
# wildos-fingerprint wildos-android11-runtime). fprintd and its PAM module
# come with wildos-fingerprint. An image without them would have a
# Fingerprint page that never finds a sensor, so the build stops instead.
#
# The Pixel keeps its stack off until a runbook step, because its first
# start writes Trusty's storage to the RPMB for good; on the 6T we
# approved qseecomd's routine RPMB and persist writes (2026-12-05), so the
# stack starts at every boot. The setup and prepare units come with it.
set -e
missing=""
for p in wildos-fingerprint wildos-android11-runtime fprintd libpam-fprintd; do
    dpkg-query -W -f '${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || missing="$missing $p"
done
case $(dpkg-query -W -f '${Version}' libfprint-2-2 2>/dev/null) in
    *wildos*) ;;
    *) missing="$missing libfprint-2-2(+wildos)" ;;
esac
if [ -n "$missing" ]; then
    echo "fingerprint packages missing from the image:$missing" >&2
    echo "build them: tools/build.sh -d oneplus-fajita packages -- libfprint wildos-fingerprint wildos-android11-runtime" >&2
    exit 1
fi
systemctl enable wildos-fp-fajita.timer
