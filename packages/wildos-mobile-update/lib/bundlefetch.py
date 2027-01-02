"""Fetches the parts of a RAUC verity bundle that an update needs, before
RAUC reads it (docs/updates.md, "Downloads").

RAUC streams a bundle through the kernel's network block device and asks
the server for one 4 KiB block at a time, waiting for each answer before
it asks for the next. From the phone to dl.wildos.io every answer takes
100 to 500 ms however small it is, so a 45 MB update took half an hour
while the line could carry it in seconds.

So wild-update works out beforehand which blocks RAUC will read: it hashes
the phone's two slots as RAUC does, compares them with the bundle's block
hash index, and maps every block the phone lacks to its place in the
bundle's squashfs and dm-verity hash tree. Those ranges are fetched in a
few large requests over several connections into a sparse file on the data
partition, which survives a restart. RAUC then streams the bundle from a
small server on 127.0.0.1 that answers from that file, and still fetches
from the real server anything the plan missed, so a wrong plan costs time,
never a broken install: RAUC checks every block against the signed
dm-verity root hash either way.

The running slot's hashes are also written where RAUC looks for its block
hash index, so RAUC does not spend half a minute hashing it again.
"""

import configparser
import hashlib
import http.client
import http.server
import json
import os
import re
import socketserver
import struct
import subprocess
import tempfile
import threading
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor

BLOCK = 4096
ZERO_HASH = hashlib.sha256(bytes(BLOCK)).digest()
# Requests: ranges closer than GAP are fetched as one, none longer than
# MAX_REQUEST, CONNECTIONS at once.
GAP = 256 << 10
MAX_REQUEST = 4 << 20
CONNECTIONS = 8
# Something the plan missed is fetched with this much after it, since
# RAUC's reads run forward and the kernel reads ahead.
MISS_EXTRA = 256 << 10


class FetchError(Exception):
    pass


# Byte ranges as sorted lists of [start, end).
def merge(ranges, gap=0):
    out = []
    for s, e in sorted(ranges):
        if e <= s:
            continue
        if out and s <= out[-1][1] + gap:
            out[-1][1] = max(out[-1][1], e)
        else:
            out.append([s, e])
    return out


def subtract(ranges, have):
    """The parts of ranges not in have (both merged)."""
    out, i = [], 0
    for s, e in ranges:
        while i < len(have) and have[i][1] <= s:
            i += 1
        j, cur = i, s
        while j < len(have) and have[j][0] < e:
            if have[j][0] > cur:
                out.append([cur, have[j][0]])
            cur = max(cur, have[j][1])
            j += 1
        if cur < e:
            out.append([cur, e])
    return out


def total(ranges):
    return sum(e - s for s, e in ranges)


def align(ranges, size):
    """Out to whole 4 KiB blocks: dm-verity checks whole blocks."""
    return merge([[s // BLOCK * BLOCK, min(size, -(-e // BLOCK) * BLOCK)] for s, e in ranges])


def split(ranges, gap=GAP, limit=MAX_REQUEST):
    out = []
    for s, e in merge(ranges, gap):
        while s < e:
            out.append([s, min(e, s + limit)])
            s += limit
    return out


class Remote:
    """Range reads over HTTP(S), one kept-alive connection per thread."""

    def __init__(self, url, timeout=30):
        self.url = url
        u = urllib.parse.urlsplit(url)
        self.https = u.scheme == "https"
        self.host = u.hostname
        self.port = u.port or (443 if self.https else 80)
        self.path = (u.path or "/") + ("?" + u.query if u.query else "")
        self.timeout = timeout
        self.local = threading.local()
        self.size, self.modified = self.info()

    def conn(self, fresh=False):
        c = getattr(self.local, "conn", None)
        if c is None or fresh:
            if c is not None:
                c.close()
            cls = http.client.HTTPSConnection if self.https else http.client.HTTPConnection
            c = cls(self.host, self.port, timeout=self.timeout)
            self.local.conn = c
        return c

    def request(self, start, end):
        """Bytes [start, end), retried over a new connection."""
        err = None
        for attempt in range(5):
            try:
                c = self.conn(fresh=attempt > 0)
                c.request("GET", self.path, headers={
                    "Range": f"bytes={start}-{end - 1}", "User-Agent": "wild-update/1"})
                r = c.getresponse()
                data = r.read()
                if r.status != 206:
                    raise FetchError(f"the server answered {r.status} to a range request")
                if len(data) != end - start:
                    raise FetchError("the server sent a short answer")
                return data, r
            except (OSError, http.client.HTTPException, FetchError) as e:
                err = e
                time.sleep(min(8, 0.5 * 2 ** attempt))
        raise FetchError(f"could not download the update: {err}")

    def info(self):
        _, r = self.request(0, 1)
        m = re.match(r"bytes \d+-\d+/(\d+)", r.getheader("Content-Range", ""))
        if not m:
            raise FetchError("the server did not say how big the update is")
        return int(m.group(1)), r.getheader("Last-Modified")

    def read(self, start, length):
        return self.request(start, start + length)[0]


class Cache:
    """A sparse local copy of the bundle and the ranges it holds, kept
    across restarts as long as it is for the same bundle."""

    def __init__(self, path, key, size):
        self.path = path
        self.meta = path + ".json"
        self.lock = threading.Lock()
        self.size = size
        self.have = []
        self.saved = 0
        os.makedirs(os.path.dirname(path), exist_ok=True)
        try:
            with open(self.meta) as f:
                m = json.load(f)
            if m.get("key") == key and os.path.getsize(path) == size:
                self.have = merge(m.get("have", []))
        except (OSError, ValueError):
            pass
        self.key = key
        mode = "r+b" if self.have else "w+b"
        self.f = open(path, mode)
        if not self.have:
            self.f.truncate(size)
            self.save(force=True)

    def save(self, force=False):
        now = time.monotonic()
        if not force and now - self.saved < 2:
            return
        self.saved = now
        self.f.flush()
        os.fsync(self.f.fileno())
        tmp = self.meta + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"key": self.key, "have": self.have}, f)
        os.replace(tmp, self.meta)

    def put(self, start, data):
        os.pwrite(self.f.fileno(), data, start)
        with self.lock:
            self.have = merge(self.have + [[start, start + len(data)]])
            self.save()

    def missing(self, ranges):
        with self.lock:
            return subtract(merge(ranges), self.have)

    def read(self, start, length):
        return os.pread(self.f.fileno(), length, start)

    def close(self):
        with self.lock:
            self.save(force=True)
        self.f.close()

    def discard(self):
        self.f.close()
        for p in (self.path, self.meta):
            try:
                os.unlink(p)
            except OSError:
                pass


class Fetcher:
    """Fills the cache from the remote, counting bytes for the progress."""

    def __init__(self, remote, cache, progress=None):
        self.remote = remote
        self.cache = cache
        self.progress = progress
        self.done = 0
        self.lock = threading.Lock()
        self.requests = 0

    def one(self, r):
        s, e = r
        self.cache.put(s, self.remote.read(s, e - s))
        with self.lock:
            self.done += e - s
            self.requests += 1
        if self.progress:
            self.progress(self.done)

    def fetch(self, ranges, connections=CONNECTIONS):
        todo = split(self.cache.missing(ranges))
        if not todo:
            return 0
        # Larger requests first, so the last ones to finish are short.
        todo.sort(key=lambda r: r[0] - r[1])
        with ThreadPoolExecutor(connections) as pool:
            for _ in pool.map(self.one, todo):
                pass
        return total(todo)

    def ensure(self, start, length):
        """Bytes [start, start + length), from the cache or fetched now."""
        need = self.cache.missing([[start, start + length]])
        if need:
            self.fetch(align(need, self.remote.size), connections=1)
        return self.cache.read(start, length)


# The squashfs inside the bundle (format 4.0, as RAUC makes it).
class Squashfs:
    def __init__(self, read):
        self.read = read
        sb = read(0, 96)
        (magic, self.inodes, _mtime, self.block_size, _frags, self.comp, _log, self.flags,
         _ids, major, _minor, self.root, self.bytes_used, self.id_table, _xattr,
         self.inode_table, self.dir_table, self.frag_table, self.lookup_table) = struct.unpack(
            "<IIIIIHHHHHHQQQQQQQQ", sb)
        if magic != 0x73717368 or major != 4:
            raise FetchError("the update bundle is not a squashfs this version knows")
        self.tables = (self.inode_table, self.bytes_used)
        self.meta_cache = {}

    def decompress(self, data):
        if self.comp == 1:
            import zlib
            return zlib.decompress(data)
        if self.comp in (2, 5):
            import lzma
            return lzma.decompress(data)
        raise FetchError(f"squashfs compression {self.comp} is not handled")

    def meta_block(self, pos):
        """A metadata block: its data and where the next one starts."""
        if pos not in self.meta_cache:
            (hdr,) = struct.unpack("<H", self.read(pos, 2))
            size = hdr & 0x7FFF
            data = self.read(pos + 2, size)
            if not hdr & 0x8000:
                data = self.decompress(data)
            self.meta_cache[pos] = (data, pos + 2 + size)
        return self.meta_cache[pos]

    def meta(self, table, block, offset, length):
        """length bytes of metadata starting at (block, offset) of a table."""
        pos = table + block
        out = b""
        while len(out) < length:
            data, nxt = self.meta_block(pos)
            out += data[offset:]
            offset = 0
            pos = nxt
        return out[:length]

    def inode(self, ref):
        block, offset = ref >> 16, ref & 0xFFFF
        head = self.meta(self.inode_table, block, offset, 16)
        kind = struct.unpack("<H", head[:2])[0]
        if kind == 1:
            start, _nlink, size, doff, _parent = struct.unpack(
                "<IIHHI", self.meta(self.inode_table, block, offset + 16, 16))
            return {"kind": "dir", "start": start, "size": size, "offset": doff}
        if kind == 8:
            _nlink, size, start, _parent, _idx, doff, _x = struct.unpack(
                "<IIIIHHI", self.meta(self.inode_table, block, offset + 16, 24))
            return {"kind": "dir", "start": start, "size": size, "offset": doff}
        if kind == 2:
            start, frag, foff, size = struct.unpack(
                "<IIII", self.meta(self.inode_table, block, offset + 16, 16))
            fixed = 32
        elif kind == 9:
            start, size, _sparse, _nlink, frag, foff, _x = struct.unpack(
                "<QQQIIII", self.meta(self.inode_table, block, offset + 16, 40))
            fixed = 56
        else:
            return {"kind": "other"}
        count = size // self.block_size if frag != 0xFFFFFFFF else -(-size // self.block_size)
        sizes = struct.unpack(f"<{count}I", self.meta(self.inode_table, block, offset + fixed, 4 * count))
        return {"kind": "file", "start": start, "size": size, "frag": frag,
                "frag_offset": foff, "blocks": sizes}

    def listdir(self, d):
        # The size counts three bytes for "." and "..".
        data = self.meta(self.dir_table, d["start"], d["offset"], max(0, d["size"] - 3))
        out, pos = {}, 0
        while pos + 12 <= len(data):
            count, start, _num = struct.unpack("<III", data[pos:pos + 12])
            pos += 12
            for _ in range(count + 1):
                off, _delta, _kind, nsize = struct.unpack("<HhHH", data[pos:pos + 8])
                name = data[pos + 8:pos + 9 + nsize].decode()
                pos += 9 + nsize
                out[name] = (start << 16) | off
        return out

    def files(self):
        root = self.inode(self.root)
        return {name: self.inode(ref) for name, ref in self.listdir(root).items()}

    def fragment(self, index):
        """Where a fragment block lies: (start, size on disk)."""
        (ptr,) = struct.unpack("<Q", self.read(self.frag_table + (index // 512) * 8, 8))
        data, _ = self.meta_block(ptr)
        start, size, _ = struct.unpack("<QII", data[(index % 512) * 16:(index % 512) * 16 + 16])
        return start, size & 0xFFFFFF

    def block_ranges(self, f, first=0, last=None):
        """Byte ranges of the file's data blocks first..last (inclusive),
        sparse blocks left out (they read as zeros without any I/O)."""
        pos = f["start"]
        out = []
        blocks = f["blocks"]
        last = len(blocks) - 1 if last is None else last
        for i, b in enumerate(blocks):
            n = b & 0xFFFFFF
            if first <= i <= last and n:
                out.append([pos, pos + n])
            pos += n
            if i >= last:
                break
        return out

    def file_ranges(self, f):
        out = self.block_ranges(f)
        if f["frag"] != 0xFFFFFFFF:
            start, size = self.fragment(f["frag"])
            out.append([start, start + size])
        return out

    def file_offsets(self, f):
        """The on-disk start of every data block (sizes in the same order)."""
        pos, starts = f["start"], []
        for b in f["blocks"]:
            starts.append(pos)
            pos += b & 0xFFFFFF
        return starts


def verity_layout(data_blocks):
    """dm-verity (format 1, sha256, 4 KiB blocks) as RAUC writes it after
    the data: the top level first, level 0 last. Returns the first block of
    each level, level 0 first."""
    per = BLOCK // 32
    sizes = []
    n = data_blocks
    while True:
        n = -(-n // per)
        sizes.append(n)
        if n == 1:
            break
    starts = [0] * len(sizes)
    pos = data_blocks
    for level in range(len(sizes) - 1, -1, -1):
        starts[level] = pos
        pos += sizes[level]
    return starts, sizes


def hash_device(path):
    """RAUC's block hash index of a partition: sha256 of every 4 KiB. One
    thread: on the 6T more threads only fight over the interpreter (9.6 s
    for a 2.8 GiB slot with one, 18 s with two)."""
    out = bytearray()
    fd = os.open(path, os.O_RDONLY)
    try:
        size = os.lseek(fd, 0, os.SEEK_END) // BLOCK * BLOCK
        pos = 0
        while pos < size:
            buf = os.pread(fd, min(1 << 20, size - pos), pos)
            if not buf:
                break
            mv = memoryview(buf)
            for i in range(0, len(buf) // BLOCK * BLOCK, BLOCK):
                out += hashlib.sha256(mv[i:i + BLOCK]).digest()
            pos += len(buf)
    finally:
        os.close(fd)
    return bytes(out)


def plan_image(index, target, active, offsets, sizes):
    """Which chunks of an image RAUC will read from the bundle, following
    copy_block_hash_index_image_to_dev in RAUC 1.13: a chunk comes from the
    zero chunk, the part of the target slot already written, the target
    slot's old contents not yet overwritten, the active slot, and only
    then the bundle. Returns byte ranges in the squashfs."""
    target_last = {}
    for pos in range(len(target) // 32):
        target_last[target[pos * 32:pos * 32 + 32]] = pos
    active_set = {active[i:i + 32] for i in range(0, len(active), 32)}
    written = set()
    need = []
    for c in range(len(index) // 32):
        h = index[c * 32:c * 32 + 32]
        local = (h == ZERO_HASH or h in written or target_last.get(h, -1) >= c
                 or h in active_set)
        written.add(h)
        if local or c >= len(offsets):
            continue
        # The kernel reads one block ahead in the image as RAUC reads a
        # block: without the next one, each run of blocks ended in one
        # more request to the server (about 140 an update).
        for b in (c, c + 1):
            n = sizes[b] & 0xFFFFFF if b < len(offsets) else 0
            if n:
                need.append([offsets[b], offsets[b] + n])
    return need


def read_conf_slots(path):
    """RAUC's slots from system.conf: name -> device, bootname, parent."""
    cp = configparser.ConfigParser(interpolation=None)
    cp.read(path)
    slots = {}
    for sec in cp.sections():
        if sec.startswith("slot."):
            name = sec[5:]
            slots[name] = {"device": cp[sec].get("device"), "bootname": cp[sec].get("bootname"),
                           "parent": cp[sec].get("parent"), "class": name.rsplit(".", 1)[0]}
    return slots, cp.get("system", "data-directory", fallback=None)


def slot_digest(status, name):
    cp = configparser.ConfigParser(interpolation=None)
    try:
        cp.read(status)
    except configparser.Error:
        return None
    return cp.get("slot." + name, "sha256", fallback=None)


class Download:
    """Plans and fetches an update; then serve() runs the local server RAUC
    streams from."""

    def __init__(self, url, cache_path, keyring, rauc_conf, active_boot, progress=None, log=print):
        self.url = url
        self.log = log
        self.progress = progress or (lambda *a: None)
        self.remote = Remote(url)
        self.size = self.remote.size
        self.cache = Cache(cache_path, f"{url} {self.size} {self.remote.modified}", self.size)
        self.fetcher = Fetcher(self.remote, self.cache)
        self.keyring = keyring
        self.rauc_conf = rauc_conf
        self.active_boot = active_boot
        self.misses = 0
        self.missed = 0
        self.miss_ranges = []

    def read(self, start, length):
        return self.fetcher.ensure(start, length)

    def manifest(self):
        (sigsize,) = struct.unpack(">Q", self.read(self.size - 8, 8))
        if not 0 < sigsize <= 65536 or sigsize > self.size - 8:
            raise FetchError("the update bundle has no signature")
        self.bundle_size = self.size - 8 - sigsize
        sig = self.read(self.bundle_size, sigsize)
        with tempfile.TemporaryDirectory() as d:
            sp = os.path.join(d, "sig")
            with open(sp, "wb") as f:
                f.write(sig)
            r = subprocess.run(["openssl", "cms", "-verify", "-binary", "-inform", "DER", "-in", sp,
                                "-CAfile", self.keyring, "-purpose", "any", "-out", os.path.join(d, "m")],
                               capture_output=True, text=True)
            if r.returncode != 0:
                raise FetchError("the update bundle is not signed by Wild OS: " + r.stderr.strip())
            cp = configparser.ConfigParser(interpolation=None)
            cp.read(os.path.join(d, "m"))
        if cp.get("bundle", "format", fallback="") != "verity":
            raise FetchError("the update bundle is not a verity bundle")
        self.verity_size = cp.getint("bundle", "verity-size")
        self.data_size = self.bundle_size - self.verity_size
        if self.data_size <= 0 or self.data_size % BLOCK:
            raise FetchError("the update bundle's sizes do not add up")
        return cp

    def plan(self, current_slot):
        """The byte ranges RAUC will read, and the slot hashes for RAUC."""
        t0 = time.monotonic()
        slots, datadir = read_conf_slots(self.rauc_conf)
        groups = {s["bootname"]: n for n, s in slots.items() if s["bootname"]}
        active_root = groups.get(current_slot)
        target_root = next((n for b, n in groups.items() if b != current_slot), None)
        if not active_root or not target_root:
            raise FetchError("could not tell the slots apart")

        def member(root, cls):
            for n, s in slots.items():
                if s["class"] == cls and (n == root or s["parent"] == root):
                    return n
            return None

        # Hashing the slots takes longest; it runs while the bundle's
        # signature, file tables and hash indexes download.
        work = [n for n, s in slots.items()
                if n in (member(active_root, s["class"]), member(target_root, s["class"]))]

        def hash_all():
            out = {}
            for n in work:
                try:
                    out[n] = hash_device(slots[n]["device"])
                except OSError as e:
                    self.log(f"could not read slot {n}: {e}")
            self.log(f"hashed {len(out)} slots in {time.monotonic() - t0:.0f} s")
            return out

        with ThreadPoolExecutor(1) as pool:
            hashing = pool.submit(hash_all)
            self.fetcher.fetch(align([[0, 96], [max(0, self.size - 65536 - 8), self.size]], self.size))
            mf = self.manifest()
            sq = Squashfs(self.read)
            self.fetcher.fetch(align([list(sq.tables)], self.size))
            files = sq.files()
            need = [[0, 96], list(sq.tables), [self.bundle_size, self.size]]
            images = {}
            for sec in mf.sections():
                if sec.startswith("image."):
                    cls = sec[6:].split(".")[0]
                    fn = mf.get(sec, "filename")
                    if fn in files:
                        images[fn] = cls
            for name, f in files.items():
                if f["kind"] == "file" and name not in images:
                    need += sq.file_ranges(f)
            self.fetcher.fetch(align(need, self.size))
            self.log(f"bundle tables fetched in {time.monotonic() - t0:.1f} s")
            hashes = hashing.result()

        for fn, cls in images.items():
            f = files[fn]
            idx_file = files.get(fn + ".block-hash-index")
            if not idx_file:
                need += sq.file_ranges(f)
                continue
            idx = self.read_file(sq, idx_file)
            if sq.block_size != BLOCK:
                need += sq.file_ranges(f)
                continue
            t, a = member(target_root, cls), member(active_root, cls)
            need += plan_image(idx, hashes.get(t) or b"", hashes.get(a) or b"",
                               sq.file_offsets(f), f["blocks"])

        data = align([r for r in need if r[0] < self.data_size], self.size)
        # The whole dm-verity tree (under 1% of the bundle): besides the
        # hash block of each block read, dm-verity prefetches the hash
        # blocks around it 256 KiB at a time, and each of those it waited
        # for cost a round trip to the server (a few dozen per update).
        verity = [[self.data_size, self.bundle_size]]
        self.need = merge(data + verity + [[self.bundle_size, self.size]])
        self.hashes = {n: h for n, h in hashes.items() if h}
        self.active = {member(active_root, s["class"]) for s in slots.values()} - {None}
        self.slots, self.datadir = slots, datadir
        return self.need

    def read_file(self, sq, f):
        out = bytearray()
        for i, b in enumerate(f["blocks"]):
            n = b & 0xFFFFFF
            if not n:
                out += bytes(sq.block_size)
                continue
            start = f["start"] + sum(x & 0xFFFFFF for x in f["blocks"][:i])
            data = self.read(start, n)
            out += data if b & (1 << 24) or n == sq.block_size else sq.decompress(data)
        if f["frag"] != 0xFFFFFFFF:
            start, size = sq.fragment(f["frag"])
            data = self.read(start, size)
            out += data[f["frag_offset"]:f["frag_offset"] + f["size"] - len(out)]
        return bytes(out[:f["size"]])

    def fetch(self):
        todo = self.cache.missing(self.need)
        # What the fetcher downloads, the small gaps it reads across included.
        want = total(split(todo))
        base = self.fetcher.done
        self.fetcher.progress = lambda done: self.progress(done - base, want)
        self.progress(0, want)
        t0 = time.monotonic()
        self.fetcher.fetch(todo)
        self.cache.save(force=True)
        self.log(f"fetched {want} bytes in {self.fetcher.requests} requests, "
                 f"{time.monotonic() - t0:.1f} s")
        return want

    def seed_rauc(self, status_file):
        """The running slots' block hash indexes, where RAUC looks for them
        first, so it does not hash them again. RAUC still checks each chunk
        it takes from a slot against its hash. (The slots being written are
        left alone: RAUC clears their data directories as it starts.)"""
        if not self.datadir:
            return
        for name, h in self.hashes.items():
            if name not in self.active:
                continue
            digest = slot_digest(status_file, name) or "unknown"
            d = os.path.join(self.datadir, "slot." + name, "hash-" + digest)
            os.makedirs(d, mode=0o700, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=d)
            with os.fdopen(fd, "wb") as f:
                f.write(h)
            os.replace(tmp, os.path.join(d, "block-hash-index"))

    def serve(self):
        """A server on 127.0.0.1 for RAUC: (url, stop)."""
        dl = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            # Headers and body go out as two writes: with Nagle's algorithm
            # the body waited for RAUC's delayed ACK, 40 ms on every 4 KiB
            # RAUC reads one at a time (minutes per update on the 6T).
            disable_nagle_algorithm = True

            def log_message(self, *args):
                pass

            def do_HEAD(self):
                self.answer(body=False)

            def do_GET(self):
                self.answer(body=True)

            def answer(self, body):
                m = re.match(r"bytes=(\d+)-(\d*)$", self.headers.get("Range", ""))
                if not m:
                    self.send_response(200)
                    self.send_header("Content-Length", str(dl.size))
                    self.send_header("Accept-Ranges", "bytes")
                    self.end_headers()
                    if body:
                        self.send_error(416)
                    return
                start = int(m.group(1))
                end = min(int(m.group(2)) + 1 if m.group(2) else dl.size, dl.size)
                if start >= end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{dl.size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                data = b""
                if body:
                    try:
                        data = dl.local_read(start, end - start)
                    except FetchError:
                        self.send_response(502)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {start}-{end - 1}/{dl.size}")
                self.send_header("Content-Length", str(end - start))
                self.send_header("Accept-Ranges", "bytes")
                if dl.remote.modified:
                    self.send_header("Last-Modified", dl.remote.modified)
                self.end_headers()
                if body:
                    try:
                        self.wfile.write(data)
                    except (BrokenPipeError, ConnectionResetError):
                        # RAUC closes its connections when it is done.
                        pass

        class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
            daemon_threads = True

            def handle_error(self, request, client_address):
                pass

        srv = Server(("127.0.0.1", 0), Handler)
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        name = os.path.basename(urllib.parse.urlsplit(self.url).path) or "bundle.raucb"

        def stop():
            srv.shutdown()
            srv.server_close()
        return f"http://127.0.0.1:{srv.server_address[1]}/{name}", stop

    def local_read(self, start, length):
        need = self.cache.missing([[start, start + length]])
        if need:
            with self.fetcher.lock:
                self.misses += 1
                self.missed += total(need)
                self.miss_ranges += need
            grown = [[s, min(self.size, e + MISS_EXTRA)] for s, e in need]
            self.fetcher.fetch(align(grown, self.size), connections=2)
        return self.cache.read(start, length)
