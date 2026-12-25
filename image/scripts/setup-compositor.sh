#!/bin/sh
# Chooses the session's compositor. "phoc" leaves Phoc in charge (the
# default); "wild" runs wild-compositor, the Phoc fork with the shell's window
# controls (D48). Runs after the device recipe, whose overlay may bring its
# own /etc/wild-session.env.
set -e

compositor="${1:-phoc}"
env=/etc/wild-session.env

[ -f "$env" ] && sed -i '/^WILD_COMPOSITOR=/d' "$env"

case "$compositor" in
    phoc) ;;
    wild)
        [ -x /usr/bin/wild-compositor ] || { echo "wild-compositor is not installed" >&2; exit 1; }
        echo "WILD_COMPOSITOR=wild" >> "$env" ;;
    *) echo "unknown compositor '$compositor' (phoc or wild)" >&2; exit 1 ;;
esac
