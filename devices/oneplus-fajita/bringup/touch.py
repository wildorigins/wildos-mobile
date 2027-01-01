#!/usr/bin/env python3
"""Bring-up: taps and swipes through a uinput touchscreen the size of the
6T's panel, so tests can drive the phone with nobody at it.
  touch.py tap X Y [X Y ...]
  touch.py swipe X1 Y1 X2 Y2 [ms]
  touch.py unlock [PIN]
Coordinates are panel pixels (1080 x 2340)."""
import fcntl
import os
import struct
import sys
import time

W, H = 1080, 2340
EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
BTN_TOUCH = 0x14a
ABS_X, ABS_Y = 0x00, 0x01
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2f, 0x35, 0x36, 0x39
INPUT_PROP_DIRECT = 0x01
UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_ABSBIT, UI_SET_PROPBIT = 0x40045564, 0x40045565, 0x40045567, 0x4004556e
UI_DEV_SETUP, UI_DEV_CREATE, UI_DEV_DESTROY, UI_ABS_SETUP = 0x405c5503, 0x5501, 0x5502, 0x401c5504

fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
for t in (EV_KEY, EV_ABS):
    fcntl.ioctl(fd, UI_SET_EVBIT, t)
fcntl.ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH)
fcntl.ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT)
for code, mx in ((ABS_X, W - 1), (ABS_Y, H - 1), (ABS_MT_SLOT, 9), (ABS_MT_POSITION_X, W - 1),
                 (ABS_MT_POSITION_Y, H - 1), (ABS_MT_TRACKING_ID, 65535)):
    fcntl.ioctl(fd, UI_SET_ABSBIT, code)
    # struct uinput_abs_setup: code, then input_absinfo (value min max fuzz flat res)
    fcntl.ioctl(fd, UI_ABS_SETUP, struct.pack("HxxiiiiiI", code, 0, 0, mx, 0, 0, 0))
fcntl.ioctl(fd, UI_DEV_SETUP, struct.pack("HHHH80sI", 0x06, 0x1d6b, 0x0105, 1, b"wild-bringup-touch", 0))
fcntl.ioctl(fd, UI_DEV_CREATE)
time.sleep(1.0)  # the compositor has to find the new device first


def ev(t, c, v):
    os.write(fd, struct.pack("llHHi", 0, 0, t, c, v))


def down(x, y, tid):
    ev(EV_ABS, ABS_MT_SLOT, 0)
    ev(EV_ABS, ABS_MT_TRACKING_ID, tid)
    ev(EV_ABS, ABS_MT_POSITION_X, x)
    ev(EV_ABS, ABS_MT_POSITION_Y, y)
    ev(EV_ABS, ABS_X, x)
    ev(EV_ABS, ABS_Y, y)
    ev(EV_KEY, BTN_TOUCH, 1)
    ev(EV_SYN, 0, 0)


def move(x, y):
    ev(EV_ABS, ABS_MT_POSITION_X, x)
    ev(EV_ABS, ABS_MT_POSITION_Y, y)
    ev(EV_ABS, ABS_X, x)
    ev(EV_ABS, ABS_Y, y)
    ev(EV_SYN, 0, 0)


def up():
    ev(EV_ABS, ABS_MT_TRACKING_ID, -1)
    ev(EV_KEY, BTN_TOUCH, 0)
    ev(EV_SYN, 0, 0)


cmd = sys.argv[1]
args = [int(a) for a in sys.argv[2:]] if cmd != "unlock" else []
tid = 1
if cmd == "unlock":
    # Swipe up for the PIN pad, then the PIN, on one device: the lock screen
    # times out quickly, and a new device takes a second to be picked up.
    keys = {"1": (258, 828), "2": (540, 828), "3": (816, 828), "4": (258, 1086),
            "5": (540, 1086), "6": (816, 1086), "7": (258, 1332), "8": (540, 1332),
            "9": (816, 1332), "0": (540, 1578)}
    pin = sys.argv[2] if len(sys.argv) > 2 else "123456"
    down(540, 2200, tid)
    for s in range(1, 19):
        time.sleep(0.3 / 18)
        move(540, 2200 - 1200 * s // 18)
    up()
    time.sleep(0.7)
    for d in pin:
        tid += 1
        down(*keys[d], tid)
        time.sleep(0.06)
        up()
        time.sleep(0.2)
elif cmd == "tap":
    for i in range(0, len(args), 2):
        down(args[i], args[i + 1], tid)
        time.sleep(0.06)
        up()
        tid += 1
        time.sleep(0.25)
elif cmd == "swipe":
    x1, y1, x2, y2 = args[:4]
    ms = args[4] if len(args) > 4 else 300
    steps = max(8, ms // 16)
    down(x1, y1, tid)
    for s in range(1, steps + 1):
        time.sleep(ms / 1000 / steps)
        move(x1 + (x2 - x1) * s // steps, y1 + (y2 - y1) * s // steps)
    up()
time.sleep(0.3)
fcntl.ioctl(fd, UI_DEV_DESTROY)
os.close(fd)
