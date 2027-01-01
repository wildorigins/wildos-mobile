#!/usr/bin/env python3
"""U-Boot's boot logo: the Wild OS W and diamond in full colour, rendered by
the start-up animation's own renderer (wildos-mobile-branding's
render-boot.py) and placed where Plymouth draws the same picture, so the
logo stays put from U-Boot to the PIN pad.

wildify.py calls write_bmp(); run alone it writes the logo for a look:
    logo.py OUT.bmp [SCREEN_WIDTH]
"""
import importlib.util
import math
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RENDER_BOOT = os.path.join(HERE, "..", "..", "..", "packages", "wildos-mobile-branding",
                           "tools", "render-boot.py")


def _render_boot():
    spec = importlib.util.spec_from_file_location("render_boot", RENDER_BOOT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def write_bmp(path, screen_width):
    """Writes the logo as a 24-bit BMP over black and returns the screen
    position of its top left corner. The width is a multiple of 4: U-Boot's
    24-bit BMP drawing pads rows by pixels, not bytes."""
    rb = _render_boot()
    geom = rb.geometry(screen_width)
    logo, dx, dy = rb.crop(rb.start_logo(geom["scale"]))
    logo.flush()
    w, h, stride = logo.get_width(), logo.get_height(), logo.get_stride()
    data = bytes(logo.get_data())
    bw = (w + 3) // 4 * 4
    pixels = bytearray()
    # Bottom-up rows. cairo's ARGB32 is premultiplied, which over black is
    # the colour as seen.
    for y in range(h - 1, -1, -1):
        row = data[y * stride:y * stride + w * 4]
        for x in range(0, w * 4, 4):
            pixels += row[x:x + 3]
        pixels += bytes(3 * (bw - w))
    header = struct.pack("<2sIHHI", b"BM", 54 + len(pixels), 0, 0, 54)
    info = struct.pack("<IiiHHIIiiII", 40, bw, h, 1, 24, 0, len(pixels), 2835, 2835, 0, 0)
    with open(path, "wb") as f:
        f.write(header + info + pixels)
    return math.floor(geom["canvas_left"]) + dx, math.floor(geom["canvas_top"]) + dy


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    x, y = write_bmp(sys.argv[1], int(sys.argv[2]) if len(sys.argv) == 3 else 1080)
    print(f"logo at {x},{y}")
