#!/usr/bin/env python3
"""A real RAUC install through wild-update's local bundle server
(packages/wildos-mobile-update/lib/bundlefetch.py), into loop devices that
stand in for the slots, with RAUC on a private D-Bus so the system's own
RAUC and slots are never touched.

On a phone (root), against the real server, slot a seeded from the phone's
running system and slot b empty, the result checked against the phone's
other slot when that already holds the release:

    tests/updates/rauc-stream-test.py \\
        --url https://dl.wildos.io/mobile/oneplus-fajita/bundles/B.raucb \\
        --old-system /dev/disk/by-partlabel/system_a --old-boot /dev/disk/by-partlabel/boot_a \\
        --expect-system /dev/disk/by-partlabel/system_b --expect-boot /dev/disk/by-partlabel/boot_b \\
        --expect-system-size BYTES --expect-boot-size BYTES \\
        --keyring /usr/share/wildos/update/keyring.pem --work /var/tmp/rauc-stream-test

In a container on the build PC (tests/updates/rauc-stream-test.sh), with the
bundle served from 127.0.0.1 with 300 ms on every answer. RAUC 1.13 cannot
mount bundles on kernels from 7.3 on (dm-verity reports "V -"), so there
only the plan and the start of the install can be checked.

Fails unless RAUC succeeds, slot b then holds the release's system and boot
images byte for byte, RAUC used the seeded slot indexes, and it asked the
server for no more than a few dozen blocks the plan had not fetched (the
kernel's read-ahead, blkid and the squashfs mount).
"""

import argparse
import hashlib
import importlib.util
import os
import subprocess
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(REPO, "packages", "wildos-mobile-update", "lib"))
import bundlefetch as bf  # noqa: E402

spec = importlib.util.spec_from_file_location("bft", os.path.join(REPO, "tests", "updates", "bundlefetch-test.py"))
bft = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bft)


def sh(*cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout.strip()


def size_of(path):
    with open(path, "rb") as f:
        return f.seek(0, 2)


def loop(path, src, size):
    with open(path, "wb") as f:
        f.truncate(size)
    if src:
        n = min(size, size_of(src)) // (4 << 20)
        sh("dd", f"if={src}", f"of={path}", "bs=4M", f"count={n}", "conv=notrunc,fsync", "status=none")
    return sh("losetup", "--find", "--show", path)


def sha_dev(dev, length):
    h = hashlib.sha256()
    with open(dev, "rb") as f:
        left = length
        while left:
            b = f.read(min(1 << 20, left))
            h.update(b)
            left -= len(b)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url")
    ap.add_argument("--serve", help="a bundle to serve from 127.0.0.1 instead")
    ap.add_argument("--latency", type=int, default=300)
    ap.add_argument("--old-system", required=True)
    ap.add_argument("--old-boot", required=True)
    ap.add_argument("--target-system")
    ap.add_argument("--target-boot")
    ap.add_argument("--expect-system", required=True)
    ap.add_argument("--expect-boot", required=True)
    ap.add_argument("--expect-system-size", type=int)
    ap.add_argument("--expect-boot-size", type=int)
    ap.add_argument("--keyring", required=True)
    ap.add_argument("--work", default="/tmp/raucw")
    ap.add_argument("--slot-size", type=int, default=2860)
    a = ap.parse_args()
    W = a.work
    os.makedirs(W, exist_ok=True)
    for m in ("nbd", "dm_verity", "loop"):
        subprocess.run(["modprobe", m], capture_output=True)
    sysa = loop(f"{W}/system_a", a.old_system, a.slot_size << 20)
    sysb = loop(f"{W}/system_b", a.target_system, a.slot_size << 20)
    boota = loop(f"{W}/boot_a", a.old_boot, 64 << 20)
    bootb = loop(f"{W}/boot_b", a.target_boot, 64 << 20)
    backend = f"{W}/backend"
    with open(backend, "w") as f:
        f.write(f"""#!/bin/sh
S={W}/state
case "$1" in
get-primary) cat $S.primary 2>/dev/null || echo a ;;
set-primary) echo "$2" > $S.primary ;;
get-state) cat $S.$2 2>/dev/null || echo good ;;
set-state) echo "$3" > $S.$2 ;;
get-current) echo a ;;
esac
""")
    os.chmod(backend, 0o755)
    conf = f"{W}/system.conf"
    with open(conf, "w") as f:
        f.write(f"""[system]
compatible=wildos-mobile-oneplus-fajita
bootloader=custom
mountprefix={W}/mnt
data-directory={W}/data
bundle-formats=-plain

[keyring]
path={a.keyring}

[handlers]
bootloader-custom-backend={backend}

[slot.system.0]
device={sysa}
type=raw
bootname=a

[slot.system.1]
device={sysb}
type=raw
bootname=b

[slot.boot.0]
device={boota}
type=raw
parent=system.0

[slot.boot.1]
device={bootb}
type=raw
parent=system.1
""")
    os.makedirs(f"{W}/data", exist_ok=True)
    # A bus of the test's own (GIO takes the system bus from this variable),
    # so the system's RAUC keeps its name and its slots.
    bus = f"{W}/bus.conf"
    with open(bus, "w") as f:
        f.write(f"""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>system</type><listen>unix:path={W}/bus</listen>
<auth>EXTERNAL</auth>
<policy context="default"><allow user="*"/><allow own="*"/><allow send_destination="*"/>
<allow receive_sender="*"/></policy></busconfig>
""")
    daemon = subprocess.Popen(["dbus-daemon", f"--config-file={bus}", "--nofork"])
    time.sleep(1)
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=f"unix:path={W}/bus")
    svc = subprocess.Popen(["rauc", f"--conf={conf}", f"--mount={W}/mnt", "--override-boot-slot=a", "service"],
                           stdout=open(f"{W}/service.log", "w"), stderr=subprocess.STDOUT, env=env)
    time.sleep(2)

    stats = None
    url = a.url
    if a.serve:
        url, stats = bft.serve(a.serve, a.latency)
    t0 = time.monotonic()
    dl = bf.Download(url, f"{W}/cache/bundle.raucb", a.keyring, conf, "a", log=lambda *x: print("     ", *x))
    need = dl.plan("a")
    fetched = dl.fetch()
    dl.seed_rauc(f"{W}/data/central.raucs")
    local, stop = dl.serve()
    t1 = time.monotonic()
    r = subprocess.run(["rauc", "install", local], capture_output=True, text=True, env=env)
    t2 = time.monotonic()
    stop()
    svc.terminate()
    svc.wait()
    daemon.terminate()
    print(f"      plan {bf.total(need)} bytes, fetched {fetched} in {t1 - t0:.1f} s"
          + (f" ({stats['requests']} requests)" if stats else "")
          + f"; rauc install {t2 - t1:.1f} s, {dl.misses} misses ({dl.missed} bytes) during it")
    log = open(f"{W}/service.log").read()
    for s, e in dl.miss_ranges[:200]:
        before = max((n for n in need if n[1] <= s), default=None, key=lambda n: n[1])
        print(f"      miss {s}-{e} ({e - s} bytes), {s - before[1] if before else -1} after a planned range")
    out = (r.stdout + r.stderr).strip().splitlines()
    bft.check(r.returncode == 0, "rauc install through the local server: " + (out[-1] if out else ""))
    if r.returncode != 0:
        print("\n".join(log.splitlines()[-25:]))
    for img, dev, want, n in (("system", sysb, a.expect_system, a.expect_system_size),
                              ("boot", bootb, a.expect_boot, a.expect_boot_size)):
        n = n or size_of(want)
        bft.check(sha_dev(dev, n) == sha_dev(want, n), f"slot b {img} matches the release")
    # The kernel reads one block past each run it reads and probes a few
    # when the bundle is mounted: about 45 for 1204 to 1147.
    bft.check(dl.misses <= 80, f"RAUC read only {dl.misses} ranges the plan had not fetched")
    bft.check("Building new hash index for active_slot" not in log,
              "RAUC used the seeded slot indexes")
    for line in log.splitlines():
        if "access stats for" in line:
            print("     ", line.split("access stats for ", 1)[-1][:120])
    for d in (sysa, sysb, boota, bootb):
        subprocess.run(["losetup", "-d", d])
    print("failed: " + ", ".join(bft.FAILED) if bft.FAILED else "all passed")
    return 1 if bft.FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
