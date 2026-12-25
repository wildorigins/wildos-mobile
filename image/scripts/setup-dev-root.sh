#!/bin/sh
# Development images only (the qemu devices): the emulator tooling logs in
# on the serial console as the phone's user and becomes root with sudo and
# the development PIN (tools/emu.py). Phone images have no sudo at all; the
# Settings app's pkexec helper is the only privileged path there (D36, D47).
set -e

user="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $1; exit }')"
[ -n "$user" ] || { echo "no user" >&2; exit 1; }
echo "$user ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wildos-dev
chmod 0440 /etc/sudoers.d/wildos-dev
