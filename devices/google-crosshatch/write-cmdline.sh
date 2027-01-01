#!/bin/sh
# The kernel command line, without the root: tools/wild-release adds the
# data partition and the system image's hash when it makes the boot image.
# The mobile.* values tell Mobian's firmware hooks which phone this is.
# Kept short, as on the 6T: the bootloader appends its own androidboot.*
# values, and anything long here can push androidboot.slot_suffix off the
# end of the kernel's 2 KB.
set -e

echo "mobile.qcomsoc=qcom/sdm845 mobile.vendor=google mobile.model=crosshatch \
quiet splash loglevel=3 vt.global_cursor_default=0 logo.nologo fbcon=vc:2-6 \
plymouth.ignore-serial-consoles panic=10" | tr -s ' ' > /boot/cmdline.txt
cat /boot/cmdline.txt
