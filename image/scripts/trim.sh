#!/bin/sh
# Takes out what a Wild OS phone never uses (see docs/performance.md,
# "Image trimming", for the measurements). Runs after our packages are in,
# so wildos-mobile-performance's dpkg filter already keeps documentation out
# of anything installed from here on.
set -e
export DEBIAN_FRONTEND=noninteractive

# The rootfs is an explicit list (rootfs.yaml), so none of these should
# arrive; any that a later Depends brings back is removed here, with
# whatever it alone pulled in:
#   locales-all              every locale precompiled (230 MB); the two the
#                            phone offers are generated below instead
#   gstreamer1.0-plugins-bad ONNX runtime and oneDNN (60 MB) for filters no
#                            Wild OS app uses, and Rygel, a UPnP media server
#   colord, libsane1         colour calibration and scanner daemons
#   gnome-control-center     GNOME's Settings; wild-settings replaces it
#   gnome-online-accounts    online accounts: Wild OS has none, and its two
#                            daemons ran at every login
#   avahi-daemon             mDNS: announces the phone on every network and
#                            wakes it for every multicast packet
#   fwupd                    firmware updates for PC hardware
#   gvfs-backends            SMB, AFC and network shares for the file dialog
#   libqt5gui5t64            Qt 5; every Wild OS app is Qt 6
#   gnome-backgrounds, desktop-base   desktop wallpapers and GRUB themes
remove="locales-all gstreamer1.0-plugins-bad rygel colord libsane1
gnome-control-center gnome-control-center-data gnome-online-accounts
avahi-daemon fwupd gvfs-backends libqt5gui5t64 gnome-backgrounds desktop-base"

installed=""
for p in $remove; do
    dpkg -s "$p" >/dev/null 2>&1 && installed="$installed $p"
done

if [ -n "$installed" ]; then
    # Removing these also removes Mobian's and Phosh's metapackages, which
    # depend on them. Everything else installed stays: it is all marked as
    # wanted first. Then only what the removed packages pulled in, and
    # nothing left needs, is marked as removable for autoremove.
    apt-mark manual $(dpkg-query -W -f='${binary:Package}\n') >/dev/null
    pulled="$(apt-cache depends --recurse --installed --no-recommends --no-suggests \
        --no-conflicts --no-breaks --no-replaces --no-enhances $installed \
        | grep -v '^ ' | grep -v '<' | sort -u)"
    # shellcheck disable=SC2086
    apt-mark auto $pulled >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    apt-get purge -y $installed
    apt-get autoremove --purge -y
fi

# The locales the phone offers, generated instead of shipped precompiled.
if [ -f /etc/locale.gen ]; then
    sed -i 's/^# *\(en_GB.UTF-8 UTF-8\)/\1/; s/^# *\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen
    # It rebuilds every language, so only when one of these two is missing.
    [ "$(locale -a | grep -cE '^en_(GB|US)\.utf8$')" = 2 ] || locale-gen
fi

# Packages unpacked before wildos-mobile-performance's dpkg filter still
# have their documentation and translations; the same rules apply to them.
find /usr/share/doc -type f ! -name copyright -delete
find /usr/share/doc -type d -empty -delete
rm -rf /usr/share/man/* /usr/share/info/* /usr/share/help/* /usr/share/gtk-doc/* /usr/share/lintian/*
find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name locale.alias ! -name en ! -name en_GB -exec rm -rf {} +

# Nothing from the image build's logs belongs on the phone's flash.
rm -rf /var/log/journal/*
find /var/log -type f -exec truncate --size=0 {} +
