#!/usr/bin/env python3
"""Checks the update download plan (packages/wildos-mobile-update/lib/bundlefetch.py)
against two real releases, without a phone or RAUC.

    tests/updates/bundlefetch-test.py --old build/fajita/release/OLD \\
        --new build/fajita/release/NEW --keyring build/release-keys/update-ca.pem \\
        [--target build/fajita/release/OTHER] [--url https://dl.wildos.io/...raucb]
        [--latency 300]

OLD's images stand in for the active slot, --target's (OLD's when not
given) for the slot being written. Without --url, NEW's bundle is served
from 127.0.0.1 with --latency ms on every answer, as dl.wildos.io answers
from the phone. The test plans and fetches the update, then rebuilds NEW's
system and boot images from the slots and the fetched blocks the way RAUC
does, and fails unless both match NEW byte for byte and every fetched
bundle block matches its dm-verity hash. It also runs the small helpers'
own checks.
"""

import argparse
import configparser
import hashlib
import http.server
import os
import re
import socketserver
import sys
import tempfile
import threading
import time

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(REPO, "packages", "wildos-mobile-update", "lib"))
import bundlefetch as bf  # noqa: E402

FAILED = []


def check(ok, what):
    print(("ok   " if ok else "FAIL ") + what, flush=True)
    if not ok:
        FAILED.append(what)


def helpers():
    check(bf.merge([[5, 9], [0, 3], [3, 4], [20, 30]]) == [[0, 4], [5, 9], [20, 30]], "merge")
    check(bf.merge([[0, 3], [5, 9]], gap=2) == [[0, 9]], "merge with a gap")
    check(bf.subtract([[0, 10], [20, 30]], [[2, 4], [8, 22]]) == [[0, 2], [4, 8], [22, 30]], "subtract")
    check(bf.subtract([[0, 10]], []) == [[0, 10]], "subtract nothing")
    check(bf.align([[100, 200], [4095, 4097]], 10000) == [[0, 8192]], "align to blocks")
    check(bf.split([[0, 10 << 20]], limit=4 << 20) == [[0, 4 << 20], [4 << 20, 8 << 20], [8 << 20, 10 << 20]],
          "split long ranges")
    starts, sizes = bf.verity_layout(300000)
    check(sizes == [2344, 19, 1] and starts == [300020, 300001, 300000], "verity layout")
    local_server()


def local_server():
    """RAUC reads one 4 KiB block at a time through the local server, so
    each answer has to come back at once (it took 40 ms with Nagle's
    algorithm on, waiting for the client's delayed ACK)."""
    import http.client
    import urllib.parse
    dl = object.__new__(bf.Download)
    dl.url = "http://example.invalid/b.raucb"
    dl.size = 1 << 30
    dl.remote = type("Remote", (), {"modified": None})()
    dl.local_read = lambda start, length: bytes([start // 4096 % 251]) * length
    url, stop = dl.serve()
    u = urllib.parse.urlsplit(url)
    c = http.client.HTTPConnection(u.hostname, u.port, timeout=10)
    n, right = 100, True
    t0 = time.monotonic()
    for i in range(n):
        c.request("GET", u.path, headers={"Range": f"bytes={i * 4096}-{i * 4096 + 4095}"})
        r = c.getresponse()
        right = right and r.status == 206 and r.read() == bytes([i % 251]) * 4096
    each = (time.monotonic() - t0) / n * 1000
    c.close()
    stop()
    check(right, "the local server answers ranges")
    check(each < 10, f"the local server answers a 4 KiB read in {each:.1f} ms")


def serve(path, latency):
    size = os.path.getsize(path)
    stats = {"requests": 0}

    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def do_GET(self):
            m = re.match(r"bytes=(\d+)-(\d+)$", self.headers.get("Range", ""))
            s, e = int(m.group(1)), int(m.group(2)) + 1
            time.sleep(latency / 1000)
            stats["requests"] += 1
            with open(path, "rb") as f:
                f.seek(s)
                data = f.read(e - s)
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {s}-{e - 1}/{size}")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Last-Modified", "Sat, 19 Dec 2026 11:47:00 GMT")
            self.end_headers()
            self.wfile.write(data)

    class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
        daemon_threads = True

    srv = S(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{srv.server_address[1]}/{os.path.basename(path)}", stats


def bundle_of(d):
    return next(os.path.join(d, f) for f in os.listdir(d) if f.endswith(".raucb"))


def rebuild(dl, sq, f, index, target, active, target_data, active_data):
    """The image RAUC writes, from the slots and the fetched blocks only;
    None for a block the plan did not fetch."""
    offsets = sq.file_offsets(f)
    tl = {}
    for pos in range(len(target) // 32):
        tl[target[pos * 32:pos * 32 + 32]] = pos
    ai = {}
    for pos in range(len(active) // 32):
        ai.setdefault(active[pos * 32:pos * 32 + 32], pos)
    out = hashlib.sha256()
    written = {}
    missing = 0
    for c in range(len(index) // 32):
        h = index[c * 32:c * 32 + 32]
        if h == bf.ZERO_HASH:
            data = bytes(bf.BLOCK)
        elif h in written:
            data = written[h]
        elif tl.get(h, -1) >= c:
            p = tl[h] * bf.BLOCK
            data = target_data[p:p + bf.BLOCK]
        elif h in ai:
            p = ai[h] * bf.BLOCK
            data = active_data[p:p + bf.BLOCK]
        else:
            n = f["blocks"][c] & 0xFFFFFF
            if not n:
                data = bytes(bf.BLOCK)
            elif dl.cache.missing([[offsets[c], offsets[c] + n]]):
                missing += 1
                data = bytes(bf.BLOCK)
            else:
                data = dl.cache.read(offsets[c], n)
        written.setdefault(h, data)
        out.update(data)
    return out.hexdigest(), missing


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--old")
    ap.add_argument("--new")
    ap.add_argument("--target")
    ap.add_argument("--keyring")
    ap.add_argument("--url")
    ap.add_argument("--latency", type=int, default=300)
    args = ap.parse_args()
    helpers()
    if not args.new:
        return 1 if FAILED else 0
    target = args.target or args.old
    work = tempfile.mkdtemp(prefix="bundlefetch-")
    conf = os.path.join(work, "system.conf")
    with open(conf, "w") as c:
        c.write(f"""[system]
compatible=test
data-directory={work}/rauc
[slot.system.0]
device={args.old}/system.img
bootname=a
[slot.system.1]
device={target}/system.img
bootname=b
[slot.boot.0]
device={args.old}/boot.img
parent=system.0
[slot.boot.1]
device={target}/boot.img
parent=system.1
""")
    if args.url:
        url, stats = args.url, None
    else:
        url, stats = serve(bundle_of(args.new), args.latency)
    t0 = time.monotonic()
    dl = bf.Download(url, os.path.join(work, "cache", "bundle.raucb"), args.keyring, conf, "a",
                     log=lambda *a: print("     ", *a))
    need = dl.plan("a")
    t1 = time.monotonic()
    got = dl.fetch()
    t2 = time.monotonic()
    print(f"      plan {bf.total(need)} bytes in {len(need)} ranges, {t1 - t0:.1f} s; "
          f"fetch {got} bytes, {t2 - t1:.1f} s" + (f"; {stats['requests']} requests" if stats else ""))

    mf = dl.manifest()
    salt = bytes.fromhex(mf.get("bundle", "verity-salt"))
    starts, _ = bf.verity_layout(dl.data_size // bf.BLOCK)
    bad = 0
    checked = 0
    for s, e in need:
        for blk in range(s // bf.BLOCK, e // bf.BLOCK):
            if blk >= dl.data_size // bf.BLOCK:
                continue
            hb = starts[0] + blk // 128
            if dl.cache.missing([[hb * bf.BLOCK, hb * bf.BLOCK + bf.BLOCK]]):
                bad += 1
                continue
            entry = dl.cache.read(hb * bf.BLOCK + (blk % 128) * 32, 32)
            if hashlib.sha256(salt + dl.cache.read(blk * bf.BLOCK, bf.BLOCK)).digest() != entry:
                bad += 1
            checked += 1
    check(bad == 0 and checked > 0, f"{checked} fetched blocks match their dm-verity hashes")

    sq = bf.Squashfs(dl.cache.read)
    files = sq.files()
    for img, slot_old, slot_target in (("system.img", "system.0", "system.1"), ("boot.img", "boot.0", "boot.1")):
        f = files[img]
        index = dl.read_file(sq, files[img + ".block-hash-index"])
        with open(os.path.join(target, img), "rb") as t, open(os.path.join(args.old, img), "rb") as a:
            digest, missing = rebuild(dl, sq, f, index, dl.hashes[slot_target], dl.hashes[slot_old],
                                      t.read(), a.read())
        check(missing == 0, f"{img}: every block the bundle must give was fetched")
        check(digest == sha(os.path.join(args.new, img)), f"{img}: rebuilt image matches the release")

    # RAUC's own index files, where it reads them.
    dl.seed_rauc(os.path.join(work, "none.raucs"))
    for name in ("system.0", "boot.0"):
        p = os.path.join(work, "rauc", "slot." + name, "hash-unknown", "block-hash-index")
        check(open(p, "rb").read() == dl.hashes[name], f"RAUC index for the running {name} written")
    check(not os.path.exists(os.path.join(work, "rauc", "slot.system.1", "hash-unknown", "block-hash-index")),
          "no RAUC index for the slot being written")
    print("failed: " + ", ".join(FAILED) if FAILED else "all passed")
    return 1 if FAILED else 0


if __name__ == "__main__":
    sys.exit(main())
