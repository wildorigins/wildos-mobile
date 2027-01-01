#!/usr/bin/env python3
"""Packs an Android boot image, header v0, the way postmarketOS and Mobian
do for sdm845 (base 0, page 4096, DTB appended to the kernel).

    mkboot.py <kernel+dtb> <ramdisk> <cmdline> <out.img>
"""
import hashlib
import struct
import sys

PAGE = 4096


def pad(b):
    return b + b"\0" * (-len(b) % PAGE)


def main():
    kernel_path, ramdisk_path, cmdline, out = sys.argv[1:5]
    kernel = open(kernel_path, "rb").read()
    ramdisk = open(ramdisk_path, "rb").read()
    cmd = cmdline.encode()
    if len(cmd) > 511:
        sys.exit("cmdline longer than 511 bytes")

    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, b""):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    ident = sha.digest().ljust(32, b"\0")

    header = b"ANDROID!" + struct.pack(
        "<10I",
        len(kernel), 0x00008000,
        len(ramdisk), 0x01000000,
        0, 0x00f00000,
        0x00000100,
        PAGE,
        0,  # header version
        0,  # os version
    )
    header += b"\0" * 16  # name
    header += cmd.ljust(512, b"\0")
    header += ident
    header += b"\0" * 1024  # extra cmdline
    with open(out, "wb") as f:
        f.write(pad(header) + pad(kernel) + pad(ramdisk))


main()
