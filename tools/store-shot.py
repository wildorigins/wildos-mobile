#!/usr/bin/env python3
"""Saves a phone screenshot as one of an app's Store screenshots, at half
the Pixel 6's size (540x1200), which is sharp in the Store's viewer and a
fraction of the bytes.

    tools/store-shot.py SHOT.png apps/APP/screenshots/N-name.png
"""
import os
import sys

from PIL import Image

src, dst = sys.argv[1], sys.argv[2]
img = Image.open(src).convert("RGB")
img = img.resize((img.width // 2, img.height // 2), Image.LANCZOS)
os.makedirs(os.path.dirname(dst), exist_ok=True)
img.save(dst, optimize=True)
print(dst, img.size, os.path.getsize(dst))
