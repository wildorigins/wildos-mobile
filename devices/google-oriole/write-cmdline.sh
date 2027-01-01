#!/bin/sh
# The kernel command line, without the root: tools/wild-release adds the
# data partition and the system image's hash. U-Boot appends it to the stock
# bootloader's line, which brings androidboot.slot_suffix, the serial number
# and console=null; console=tty0 comes after, so the console is a real
# terminal (the initramfs and a rescue shell need one).
#
# Nothing is ever drawn on the panel as text: fbcon takes only consoles 2
# to 6, so tty1 (the console, and Plymouth's) and tty7 (the session) stay on
# the dummy console. Kernel and boot messages still reach the journal and,
# on development images (wildos.dev=1), the USB bridge's serial console.
# U-Boot's "showing every message" entry appends fbcon=vc:1-6 and
# plymouth.enable=0, which win over these.
#
# The two pKVM settings are what the stock bootloader gives its own kernel
# and what pixel6-mainline-nura passes under U-Boot.
#
# coredump_filter adds the ELF headers of mapped files to every core (the
# kernel's default here leaves them out), without which a crash's stack
# cannot be matched to its libraries and reads as bare addresses.
set -e

echo "clk_ignore_unused regulator_ignore_unused id_aa64mmfr1.vh=0 kvm-arm.mode=nvhe \
console=tty0 quiet splash loglevel=3 vt.global_cursor_default=0 logo.nologo \
fbcon=vc:2-6 panic=10 coredump_filter=0x33 \
systemd.journald.forward_to_kmsg=1 systemd.journald.max_level_kmsg=info" \
    | tr -s ' ' > /boot/cmdline.txt
cat /boot/cmdline.txt
