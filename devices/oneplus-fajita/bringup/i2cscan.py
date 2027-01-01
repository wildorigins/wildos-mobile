#!/usr/bin/env python3
"""Bring-up: lists the addresses that answer a one-byte read on an I2C bus
(i2c-tools is not in the image). I2C_SLAVE_FORCE, so addresses a driver
holds are tried too; a read changes nothing on these camera parts.
  i2cscan.py 16"""
import fcntl
import os
import sys

I2C_SLAVE_FORCE = 0x0706
bus = int(sys.argv[1])
fd = os.open(f"/dev/i2c-{bus}", os.O_RDWR)
found = []
for addr in range(0x08, 0x78):
    try:
        fcntl.ioctl(fd, I2C_SLAVE_FORCE, addr)
        os.read(fd, 1)
        found.append(f"0x{addr:02x}")
    except OSError:
        pass
os.close(fd)
print(f"i2c-{bus}:", " ".join(found) if found else "nothing answered")
