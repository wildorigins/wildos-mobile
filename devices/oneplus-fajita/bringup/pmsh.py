#!/usr/bin/env python3
"""Drives the postmarketOS initramfs debug shell (telnet on 172.16.42.1 over
USB networking), which a pmOS boot image gives when booted from RAM with
`fastboot boot` and no pmOS install on the phone. Nothing is written to
the phone.

    pmsh.py run 'cat /proc/partitions' ...
    pmsh.py backup <out-dir> persist modemst1 ...   # named partitions
    pmsh.py backup <out-dir> --max-mib 64           # every partition up to 64 MiB
    pmsh.py dump <file> 'dd if=/dev/sda bs=4096 count=6'

A backup copies each partition as gzip | base64, decodes it here and checks
its sha256 against the one the phone computes of the raw partition.
"""
import base64
import gzip
import hashlib
import os
import socket
import sys
import time

HOST = "172.16.42.1"
END = "__WILD_END__"
BEGIN = "__WILD_BEGIN__"


class Shell:
    def __init__(self):
        self.sock = socket.create_connection((HOST, 23), timeout=10)
        self.sock.settimeout(0.5)
        self._drain(3)
        self.run("stty -echo; export TERM=dumb")

    def _drain(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                if not self.sock.recv(65536):
                    break
            except socket.timeout:
                pass

    def run(self, cmd, timeout=600):
        # The prompt and its cursor query can land in the next command's
        # read, so output is taken only between a start and an end marker.
        self.sock.sendall(f"echo {BEGIN}; {cmd} 2>&1; echo; echo {END}\r\n".encode())
        buf = bytearray()
        marker = f"\n{END}".encode()
        last = time.time()
        while time.time() - last < timeout:
            try:
                chunk = self.sock.recv(1 << 20)
            except socket.timeout:
                continue
            if not chunk:
                raise ConnectionError("shell closed")
            buf += chunk
            last = time.time()
            tail = bytes(buf[-64:]).replace(b"\r", b"")
            if marker + b"\n" in tail and f"{BEGIN}\n".encode() in bytes(buf).replace(b"\r", b""):
                break
        else:
            raise TimeoutError(cmd)
        text = bytes(buf).replace(b"\r", b"").replace(b"\x1b[6n", b"")
        start = text.find(f"{BEGIN}\n".encode())
        if start < 0:
            raise ValueError(f"no start marker for {cmd}")
        text = text[start + len(BEGIN) + 1:]
        cut = text.rfind(marker)
        return text[:cut].decode(errors="replace").strip("\n")


def backup(sh, out, names, max_mib):
    os.makedirs(out, exist_ok=True)
    table = {}
    for line in sh.run("cd /dev/disk/by-partlabel && for p in *; do echo $p $(blockdev --getsize64 $p); done").splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].isdigit():
            table[parts[0]] = int(parts[1])
    with open(os.path.join(out, "partitions.txt"), "w") as f:
        for n, s in sorted(table.items()):
            f.write(f"{n} {s}\n")
    if not names:
        names = sorted(n for n, s in table.items() if s <= max_mib << 20)
    bad = 0
    for n in names:
        if n not in table:
            print(f"{n}: no such partition")
            bad += 1
            continue
        dev = f"/dev/disk/by-partlabel/{n}"
        phone_sum = sh.run(f"sha256sum {dev}").split()[0]
        data = gzip.decompress(base64.b64decode(sh.run(f"gzip -c {dev} | base64")))
        host_sum = hashlib.sha256(data).hexdigest()
        with open(os.path.join(out, f"{n}.img"), "wb") as f:
            f.write(data)
        ok = host_sum == phone_sum and len(data) == table[n]
        bad += not ok
        line = f"{host_sum}  {n}.img"
        with open(os.path.join(out, "SHA256SUMS"), "a") as f:
            f.write(line + "\n")
        print(f"{n} {len(data)} {'ok' if ok else f'MISMATCH phone={phone_sum} size={table[n]}'}", flush=True)
    return bad


def main():
    sh = Shell()
    if sys.argv[1] == "run":
        for cmd in sys.argv[2:]:
            print(f"### {cmd}")
            print(sh.run(cmd), flush=True)
    elif sys.argv[1] == "put":
        # pmsh.py put <local> <remote>: copies a file into the shell's RAM.
        src, dst = sys.argv[2], sys.argv[3]
        data = open(src, "rb").read()
        b64 = base64.b64encode(data).decode()
        sh.run(f": > {dst}.b64")
        for i in range(0, len(b64), 3072):
            sh.run(f"echo {b64[i:i + 3072]} >> {dst}.b64")
        sh.run(f"base64 -d {dst}.b64 > {dst} && rm {dst}.b64 && chmod 755 {dst}")
        remote = sh.run(f"sha256sum {dst}").split()[0]
        ok = remote == hashlib.sha256(data).hexdigest()
        print(f"{dst} {len(data)} {'ok' if ok else 'MISMATCH'}")
        sys.exit(0 if ok else 1)
    elif sys.argv[1] == "dump":
        # pmsh.py dump <file> '<command writing bytes>': saves its output.
        data = gzip.decompress(base64.b64decode(sh.run(f"{sys.argv[3]} | gzip -c | base64")))
        with open(sys.argv[2], "wb") as f:
            f.write(data)
        print(f"{sys.argv[2]} {len(data)} {hashlib.sha256(data).hexdigest()}")
    elif sys.argv[1] == "backup":
        out, rest = sys.argv[2], sys.argv[3:]
        max_mib = 0
        if rest[:1] == ["--max-mib"]:
            max_mib, rest = int(rest[1]), []
        sys.exit(1 if backup(sh, out, rest, max_mib) else 0)


main()
