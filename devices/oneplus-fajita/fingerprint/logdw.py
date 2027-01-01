#!/usr/bin/env python3
"""Stands in for Android's logd during bring-up: binds /dev/socket/logdw (or
the path given) and prints what liblog writes there, one line per message,
so the vendor HAL's own log can be read on Wild OS.

Each datagram is liblog's header (log id u8, tid u16, seconds u32,
nanoseconds u32), then for text logs the priority byte, the tag and the
message, each NUL-terminated."""
import os
import socket
import struct
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "/dev/socket/logdw"
os.makedirs(os.path.dirname(path), exist_ok=True)
if os.path.exists(path):
    os.unlink(path)
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
s.bind(path)
os.chmod(path, 0o666)
PRI = "??VDIWEF"
while True:
    d = s.recv(65536)
    if len(d) < 12:
        continue
    log_id, tid, sec, nsec = struct.unpack("<BHII", d[:11])
    body = d[11:]
    if log_id == 2 or not body:  # events log: binary, skip
        continue
    pri = body[0]
    rest = body[1:].split(b"\0")
    tag = rest[0].decode(errors="replace")
    msg = rest[1].decode(errors="replace") if len(rest) > 1 else ""
    print(f"{PRI[pri] if pri < len(PRI) else pri} {tag}: {msg}", flush=True)
