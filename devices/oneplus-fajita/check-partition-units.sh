#!/bin/sh
# 99-wildos-partitions.rules hides the Android partitions from systemd except
# the ones it names. A unit that waits for a hidden one waits for ever, so an
# image where a package brings such a unit does not build. $1: another root.
set -e
root="${1:-}"
rule="$root/usr/lib/udev/rules.d/99-wildos-partitions.rules"
kept="$(sed -n 's/.*ENV{PARTNAME}!="\([^"]*\)".*/\1/p' "$rule" | tr '|' ' ')"
[ -n "$kept" ] || { echo "no partitions named in $rule" >&2; exit 1; }
wanted="$(
    grep -rhoE 'dev-disk-by\\x2dpartlabel-[^ ]+\.device' "$root/usr/lib/systemd" "$root/etc/systemd" 2>/dev/null |
        sed 's/.*partlabel-//; s/\.device$//; s/\\x2d/-/g'
    grep -rhE '^(What|BindsTo|Requires|After|RequiresMountsFor)=.*/dev/disk/by-partlabel/' \
        "$root/usr/lib/systemd" "$root/etc/systemd" 2>/dev/null |
        grep -oE 'by-partlabel/[^ ]+' | sed 's/.*\///'
    grep -hsvE '^[[:space:]]*#' "$root/etc/crypttab" "$root/etc/fstab" |
        grep -oE '(by-partlabel/|PARTLABEL=)[^[:space:]]+' | sed 's/.*[/=]//'
)"
bad=""
for p in $(echo "$wanted" | sort -u); do
    case " $kept " in *" $p "*) ;; *) bad="$bad $p" ;; esac
done
[ -z "$bad" ] || { echo "units wait for partitions hidden in $rule:$bad" >&2; exit 1; }
