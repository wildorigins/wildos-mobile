#!/bin/sh
# The kernel command line, without the root: tools/wild-release adds the
# data partition and the system image's hash when it makes the boot image.
# The mobile.* values tell Mobian's firmware hooks which phone this is.
# Kept short: the bootloader appends about 1.5 KB of its own and the kernel
# keeps 2 KB, so anything long here pushes androidboot.serialno (the
# last thing it adds) off the end.
# TODO (Stage 2): the 1.5 KB figure is the Qualcomm ABL behaviour the
# other ports measured; how much Samsung's ABL appends on this phone
# is unverified until the stock boot image / a first boot log says.
#
# Nothing is ever drawn on the panel as text, as on the Pixel: fbcon takes
# only consoles 2 to 6, so tty1 (the console, Plymouth's and the session's)
# stays on the dummy console, and Plymouth leaves the serial console the
# device tree names alone. Start and shutdown messages still reach the
# journal and the USB bridge.
set -e

echo "mobile.qcomsoc=qcom/sm7150 mobile.vendor=samsung mobile.model=a71 \
quiet splash loglevel=3 vt.global_cursor_default=0 logo.nologo fbcon=vc:2-6 \
plymouth.ignore-serial-consoles panic=10" | tr -s ' ' > /boot/cmdline.txt
cat /boot/cmdline.txt
