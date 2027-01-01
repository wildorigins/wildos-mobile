#!/usr/bin/env python3
"""Bring-up: tells whether another process holds an exclusive grab
(EVIOCGRAB) on an evdev device, by trying to take one and letting it go.
  grabcheck.py /dev/input/event5"""
import errno
import fcntl
import os
import sys

EVIOCGRAB = 0x40044590
fd = os.open(sys.argv[1], os.O_RDONLY)
try:
    fcntl.ioctl(fd, EVIOCGRAB, 1)
    fcntl.ioctl(fd, EVIOCGRAB, 0)
    print("not grabbed")
except OSError as e:
    print("grabbed by someone else" if e.errno == errno.EBUSY else f"error {e}")
os.close(fd)
