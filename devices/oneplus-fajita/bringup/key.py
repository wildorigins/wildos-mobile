#!/usr/bin/env python3
"""Bring-up: presses keys through a uinput device, for waking the screen
(KEY_POWER, the default) or typing in unattended tests.
  key.py [code ...] (116 KEY_POWER, 143 KEY_WAKEUP, 28 KEY_ENTER)
  key.py type TEXT   digits and Enter (\\n), on one device"""
import fcntl
import os
import struct
import sys
import time

DIGITS = {"1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11, "\n": 28}
if len(sys.argv) > 2 and sys.argv[1] == "type":
    codes = [DIGITS[c] for c in sys.argv[2].replace("\\n", "\n")]
else:
    codes = [int(a) for a in sys.argv[1:]] or [116]
UI_SET_EVBIT, UI_SET_KEYBIT = 0x40045564, 0x40045565
UI_DEV_SETUP, UI_DEV_CREATE, UI_DEV_DESTROY = 0x405c5503, 0x5501, 0x5502
EV_SYN, EV_KEY = 0, 1

fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
for c in set(codes):
    fcntl.ioctl(fd, UI_SET_KEYBIT, c)
setup = struct.pack("HHHH80sI", 0x06, 0x1d6b, 0x0104, 1, b"wild-bringup-keys", 0)
fcntl.ioctl(fd, UI_DEV_SETUP, setup)
fcntl.ioctl(fd, UI_DEV_CREATE)
time.sleep(1)  # the compositor has to find the new device first


def ev(t, c, v):
    os.write(fd, struct.pack("llHHi", 0, 0, t, c, v))


for c in codes:
    ev(EV_KEY, c, 1)
    ev(EV_SYN, 0, 0)
    time.sleep(0.05)
    ev(EV_KEY, c, 0)
    ev(EV_SYN, 0, 0)
    time.sleep(0.08)
time.sleep(0.3)
fcntl.ioctl(fd, UI_DEV_DESTROY)
os.close(fd)
