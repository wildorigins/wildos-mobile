#!/usr/bin/env python3
"""Talks to the fingerprint bridge's socket by hand during bring-up: sends
one command and prints what comes back until the operation ends or the time
runs out.
  fp-ctl.py SOCKET 'LIST' [seconds]"""
import socket
import sys
import time

path, cmd = sys.argv[1], sys.argv[2]
secs = float(sys.argv[3]) if len(sys.argv) > 3 else 10
END = ("ENROLLED", "MATCH", "NOMATCH", "LIST", "DELETED", "LOCKOUT", "ERROR", "OK")
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(path)
s.settimeout(0.5)
s.sendall((cmd + "\n").encode())
buf, until = b"", time.time() + secs
while time.time() < until:
    try:
        d = s.recv(4096)
    except socket.timeout:
        continue
    if not d:
        break
    buf += d
    while b"\n" in buf:
        line, buf = buf.split(b"\n", 1)
        text = line.decode(errors="replace")
        print(text, flush=True)
        if text.split(" ")[0] in END and not text.startswith("READY"):
            sys.exit(0)
