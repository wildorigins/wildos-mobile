#!/usr/bin/env python3
"""Bring-up: prints where fingers go down and up on an evdev touchscreen,
to find positions (the fingerprint sensor's, for one).
  touchlog.py /dev/input/event5 SECONDS"""
import os
import select
import struct
import sys
import time

dev, secs = sys.argv[1], float(sys.argv[2])
fd = os.open(dev, os.O_RDONLY | os.O_NONBLOCK)
EV_KEY, EV_ABS, BTN_TOUCH = 1, 3, 0x14a
ABS_MT_X, ABS_MT_Y = 0x35, 0x36
x = y = None
end = time.time() + secs
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.2)
    if not r:
        continue
    data = os.read(fd, 24 * 64)
    for i in range(0, len(data) - 23, 24):
        _, _, t, c, v = struct.unpack("llHHi", data[i:i + 24])
        if t == EV_ABS and c == ABS_MT_X:
            x = v
        elif t == EV_ABS and c == ABS_MT_Y:
            y = v
        elif t == EV_KEY and c == BTN_TOUCH:
            print(("down" if v else "up  "), x, y, flush=True)
