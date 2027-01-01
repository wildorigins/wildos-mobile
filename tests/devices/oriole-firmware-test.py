#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# oriole-firmware against made-up super partitions: no phone and no root.
# dmsetup and mount are stand-ins that put the mapped sectors together in a
# file and take the ext4 image inside apart with debugfs.
#
#   python3 -B tests/devices/oriole-firmware-test.py
import hashlib, importlib.machinery, importlib.util, os, struct, subprocess, sys, tempfile, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCRIPT = os.path.join(ROOT, "devices/google-oriole/overlays/usr/libexec/oriole-firmware")
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("oriole_firmware", SCRIPT)
fw = importlib.util.module_from_spec(importlib.util.spec_from_loader("oriole_firmware", loader))
loader.exec_module(fw)

SECTOR = 512
IMAGE = 8 << 20
FIRST, SECOND = 4 << 20, 16 << 20
SUPER_SIZE = 32 << 20
METADATA = 65536

DMSETUP = """#!/usr/bin/env python3
import os, sys
state = os.environ["FAKE_STATE"]
if "create" in sys.argv:
    out = b""
    for line in sys.stdin:
        _, count, _, dev, start = line.split()
        with open(dev, "rb") as f:
            f.seek(int(start) * 512)
            out += f.read(int(count) * 512)
    open(os.path.join(state, "mapped"), "wb").write(out)
elif "info" in sys.argv:
    print(7)
"""
MOUNT = """#!/usr/bin/env python3
import os, subprocess, sys
fs, mnt = sys.argv[2], sys.argv[-1]
image = os.path.join(os.environ["FAKE_STATE"], "mapped")
if fs != "ext4" or subprocess.run(["dumpe2fs", "-h", image], capture_output=True).returncode:
    sys.exit("wrong fs type, bad superblock")
subprocess.run(["debugfs", "-R", f"rdump / {mnt}", image], capture_output=True, check=True)
"""
UMOUNT = """#!/usr/bin/env python3
import os, shutil, sys
for name in os.listdir(sys.argv[1]):
    p = os.path.join(sys.argv[1], name)
    shutil.rmtree(p) if os.path.isdir(p) else os.unlink(p)
"""


def table(parts):
    """A liblp table: parts is [(name, offset in super or None)]."""
    p = e = b""
    n = 0
    for name, offset in parts:
        p += struct.pack("<36sIIII", name.encode(), 1, n, 0 if offset is None else 1, 0)
        if offset is not None:
            e += struct.pack("<QIQI", IMAGE // SECTOR, 0, offset // SECTOR, 0)
            n += 1
    tables = p + e
    head = struct.pack("<IHHI32sI32s", 0x414C5030, 10, 2, 128, b"", len(tables), hashlib.sha256(tables).digest())
    head += struct.pack("<IIIIII", 0, len(parts), 52, len(p), n, 24)
    return (head.ljust(128, b"\0") + tables).ljust(METADATA, b"\0")


class OrioleFirmware(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.addCleanup(self.tmp.cleanup)
        bin_ = self.path("bin")
        os.mkdir(bin_)
        for name, text in (("dmsetup", DMSETUP), ("mount", MOUNT), ("umount", UMOUNT)):
            with open(os.path.join(bin_, name), "w") as f:
                f.write(text)
            os.chmod(os.path.join(bin_, name), 0o755)
        saved = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(saved)))
        os.environ["PATH"] = f"{bin_}:{saved['PATH']}:/usr/sbin:/sbin"
        os.environ["FAKE_STATE"] = self.dir
        fw.SUPER = self.path("super")
        real = tempfile.mkdtemp
        tempfile.mkdtemp = lambda suffix=None, prefix=None, dir=None: real(suffix, prefix, self.dir)
        self.addCleanup(setattr, tempfile, "mkdtemp", real)
        self.dest = self.path("firmware")

    def path(self, name):
        return os.path.join(self.dir, name)

    def vendor(self, build, date, leave_out=()):
        tree = tempfile.TemporaryDirectory()
        self.addCleanup(tree.cleanup)
        for name in [f for f in fw.FILES if f not in leave_out] + list(fw.RENAMES):
            p = os.path.join(tree.name, "firmware", name)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as f:
                f.write(f"{build} {name}")
        with open(os.path.join(tree.name, "build.prop"), "w") as f:
            f.write(f"ro.vendor.build.date.utc={date}\nro.vendor.build.id={build}\n")
        image = self.path(f"{build}.img")
        subprocess.run(["mkfs.ext4", "-q", "-F", "-d", tree.name, image, str(IMAGE // 1024)],
                       check=True, capture_output=True)
        with open(image, "rb") as f:
            return f.read()

    def super(self, tables, images):
        geometry = struct.pack("<II32sIII", 0x616C4467, 52, b"", METADATA, len(tables), 4096).ljust(4096, b"\0")
        with open(fw.SUPER, "wb") as f:
            f.truncate(SUPER_SIZE)
            f.seek(4096)
            f.write(geometry * 2 + b"".join(tables))
            for offset, data in images:
                f.seek(offset)
                f.write(data)

    def run_it(self):
        argv, sys.argv = sys.argv, ["oriole-firmware", "--dest", self.dest]
        try:
            fw.main()
        finally:
            sys.argv = argv

    def installed(self, name="fw_bcmdhd.bin"):
        with open(os.path.join(self.dest, name)) as f:
            return f.read().split()[0]

    def marked(self):
        return os.path.exists(os.path.join(self.dest, fw.MARK))

    def test_factory_phone(self):
        self.super([table([("vendor_a", FIRST), ("vendor_b", None)])] * 2, [(FIRST, self.vendor("NEW", 200))])
        self.run_it()
        self.assertEqual(self.installed(), "NEW")
        self.assertEqual(self.installed("brcm/BCM.hcd"), "NEW")
        self.assertTrue(self.marked())

    def test_updated_phone_whose_old_vendor_was_overwritten(self):
        self.super([table([("vendor_a", FIRST)]), table([("vendor_b", SECOND)])],
                   [(FIRST, os.urandom(IMAGE)), (SECOND, self.vendor("NEW", 200))])
        self.run_it()
        self.assertEqual(self.installed(), "NEW")
        self.assertTrue(self.marked())

    def test_updated_phone_that_still_has_the_old_vendor(self):
        self.super([table([("vendor_a", FIRST)]), table([("vendor_b", SECOND)])],
                   [(FIRST, self.vendor("OLD", 100)), (SECOND, self.vendor("NEW", 200))])
        self.run_it()
        self.assertEqual(self.installed(), "NEW")

    def test_first_table_damaged(self):
        self.super([b"\0" * METADATA, table([("vendor_b", SECOND)])], [(SECOND, self.vendor("NEW", 200))])
        self.run_it()
        self.assertEqual(self.installed(), "NEW")

    def test_missing_file_leaves_no_mark(self):
        self.super([table([("vendor_a", FIRST)])], [(FIRST, self.vendor("NEW", 200, ["fw_bcmdhd.bin"]))])
        with self.assertRaises(SystemExit):
            self.run_it()
        self.assertFalse(self.marked())

    def test_no_vendor(self):
        self.super([table([("system_a", FIRST)])], [])
        with self.assertRaises(SystemExit):
            self.run_it()


if __name__ == "__main__":
    unittest.main()
