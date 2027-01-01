#!/usr/bin/env python3
"""Bring-up: reads and writes 8-bit registers of an I2C device (i2c-tools is
not in the image).
  i2creg.py BUS ADDR read REG [COUNT]
  i2creg.py BUS ADDR write REG VALUE [VALUE ...]
Numbers in any Python base (0x0c, 12)."""
import fcntl
import os
import sys

I2C_SLAVE_FORCE = 0x0706
bus, addr, op, reg = int(sys.argv[1], 0), int(sys.argv[2], 0), sys.argv[3], int(sys.argv[4], 0)
fd = os.open(f"/dev/i2c-{bus}", os.O_RDWR)
fcntl.ioctl(fd, I2C_SLAVE_FORCE, addr)
if op == "read":
    n = int(sys.argv[5], 0) if len(sys.argv) > 5 else 1
    os.write(fd, bytes([reg]))
    print(f"{addr:#04x} reg {reg:#04x}:", os.read(fd, n).hex(" "))
else:
    vals = [int(v, 0) for v in sys.argv[5:]]
    os.write(fd, bytes([reg] + vals))
    print(f"{addr:#04x} reg {reg:#04x} <- {bytes(vals).hex(' ')}")
os.close(fd)
