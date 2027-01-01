#!/usr/bin/env python3
"""The Wild OS emulator: the real x86 image in QEMU with KVM, plus remote control.

`emu.py serve` boots the image, waits for the session, logs in as root on the
serial console and then listens on a control socket. Every other command is
a client of that socket, so a person can use the QEMU window while scripts
(or an agent) tap, swipe, type, take screenshots and run commands in the
guest at the same time.

Runs inside the build container; tools/emu.sh starts it there.

    emu.py serve [--headless]
    emu.py wait                       block until the guest is logged in
    emu.py tap X Y
    emu.py swipe X1 Y1 X2 Y2 [--ms 300]  equal points make a press and hold
    emu.py path X1 Y1 X2 Y2 ... [--ms 600]  a drag through every point
    emu.py type TEXT                  types text, then nothing else
    emu.py key NAME [NAME...]         QEMU key names: ret, esc, backspace, meta_l...;
                                      power presses the power button (and wakes a sleeping guest);
                                      NAME:MS holds a key, A+B:MS holds a chord (power:800,
                                      power+volumedown:100); there power is the keyboard's power key
    emu.py shot FILE.png
    emu.py sh 'COMMAND'               runs as root in the guest, prints output
    emu.py user 'COMMAND'             runs as the session user with its Wayland env
    emu.py unlock                     swipes up and enters the PIN
    emu.py push PATH GUEST_DIR         copies a file or folder (under the repo) into the guest
    emu.py reboot                     reboots the guest, keeping changes made in it
    emu.py relogin                    logs in again after the guest restarted by itself
    emu.py stop

Coordinates are screen pixels of the phone (DEVICE_SCREEN, e.g. 440x956).
"""

import argparse
import base64
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from boot_check import Qmp, Serial, unlock_disk, wait_for_login, wait_for_socket  # noqa: E402

RUN = os.environ.get("WILDOS_EMU_DIR", "/tmp/wildos-emu")
CTL = os.path.join(RUN, "ctl.sock")
PROMPT = "WILDOS-READY# "
ABS_MAX = 32767


class Recorderless:
    def tick(self, qmp):
        pass


class Guest:
    def __init__(self, args):
        self.args = args
        self.w, self.h = (int(v) for v in args.screen.split("x"))
        self.lock = threading.Lock()
        self.ready = threading.Event()
        self.state = "booting"
        self.qmp = None
        self.serial = None

    def boot(self):
        os.makedirs(RUN, exist_ok=True)
        serial_path = os.path.join(RUN, "serial.sock")
        qmp_path = os.path.join(RUN, "qmp.sock")
        for p in (serial_path, qmp_path):
            if os.path.exists(p):
                os.remove(p)
        here = os.path.dirname(os.path.abspath(__file__))
        cmd = [os.path.join(here, "run-qemu.sh"), "--image", self.args.image,
               "--arch", self.args.arch, "--screen", self.args.screen,
               "--serial", f"unix:{serial_path},server=on,wait=off",
               "--qmp", qmp_path, "--dev-pin", self.args.pin]
        if self.args.headless:
            cmd.append("--headless")
        if self.args.persist:
            cmd.append("--persist")
        self.proc = subprocess.Popen(cmd)
        wait_for_socket(serial_path, self.proc)
        wait_for_socket(qmp_path, self.proc)
        log = open(os.path.join(RUN, "serial.log"), "w")
        self.serial = Serial(serial_path, log)
        self.qmp = Qmp(qmp_path)
        self.login()

    def login(self):
        """From power-on (or a guest reboot) to a root shell on the console."""
        started = time.monotonic()
        self.state = "waiting for the disk unlock"
        unlock_disk(self.serial, self.qmp, self.args.pin, 300, Recorderless())
        wait_for_login(self.serial, self.qmp, Recorderless(), 300)
        self.serial.expect(r"login: ", 5)
        self.state = "logging in on the serial console"
        self.serial.send(self.args.user)
        # PAM asks in the guest's language (setup can change it): any line
        # ending in a colon after the user name's echo is the prompt.
        self.serial.expect(r"\n[^\n]*: ", 60)
        self.serial.send(self.args.pin)
        self.serial.expect(r"\$ ", 120)
        self.serial.send("sudo -S -p 'pin: ' -i")
        self.serial.expect(r"pin: ", 30)
        self.serial.send(self.args.pin)
        time.sleep(2)
        self.serial.send(f"PS1='{PROMPT}'; export TERM=dumb; stty -echo")
        self.serial.expect(re.escape(PROMPT), 60)
        self.serial.buf = ""
        self.state = "ready"
        self.ready.set()
        print(f"emu: guest ready after {time.monotonic() - started:.0f}s", flush=True)

    def _relogin(self):
        try:
            self.login()
        except Exception as e:  # noqa: BLE001 - report it through status
            self.state = f"reboot failed: {type(e).__name__}: {e}"

    def _abs(self, x, y):
        ax = round(max(0, min(self.w - 1, x)) * ABS_MAX / (self.w - 1))
        ay = round(max(0, min(self.h - 1, y)) * ABS_MAX / (self.h - 1))
        return [{"type": "abs", "data": {"axis": "x", "value": ax}},
                {"type": "abs", "data": {"axis": "y", "value": ay}}]

    def _btn(self, down):
        return [{"type": "btn", "data": {"down": down, "button": "left"}}]

    def _send(self, events):
        return self.qmp.cmd("input-send-event", events=events)

    # Pointer gestures rest on their start point first, as a hand does: a
    # press that lands before the pointer has entered a surface is lost.
    def tap(self, x, y, count=1):
        self._send(self._abs(x, y))
        time.sleep(0.15)
        for i in range(count):
            if i:
                # A double tap: the second press well inside the double-click time.
                time.sleep(0.1)
            self._send(self._btn(True))
            time.sleep(0.08)
            self._send(self._btn(False))

    def swipe(self, x1, y1, x2, y2, ms):
        """A drag from one point to another; equal points make a hold."""
        steps = max(8, ms // 12)
        self._send(self._abs(x1, y1))
        time.sleep(0.15)
        self._send(self._btn(True))
        for i in range(1, steps + 1):
            t = i / steps
            self._send(self._abs(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t))
            time.sleep(ms / 1000 / steps)
        time.sleep(0.05)
        self._send(self._btn(False))

    def path(self, points, ms):
        """A drag through several points (a gesture such as swipe typing),
        at an even speed along the whole path."""
        pts = [(points[i], points[i + 1]) for i in range(0, len(points) - 1, 2)]
        segs = list(zip(pts, pts[1:]))
        lengths = [((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5 for a, b in segs]
        total = sum(lengths) or 1
        steps = max(8, ms // 12)
        self._send(self._abs(*pts[0]))
        time.sleep(0.15)
        self._send(self._btn(True))
        for i in range(1, steps + 1):
            d = total * i / steps
            for n, ((a, b), seg) in enumerate(zip(segs, lengths)):
                if d <= seg or n == len(segs) - 1:
                    t = min(1, d / seg) if seg else 1
                    self._send(self._abs(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
                    break
                d -= seg
            time.sleep(ms / 1000 / steps)
        time.sleep(0.05)
        self._send(self._btn(False))

    def keys(self, names):
        woke = ""
        for name in names:
            # The power key is the VM's ACPI power button: like a phone's, it
            # is a wakeup source, so it also wakes a guest asleep in s2idle.
            # A guest in ACPI S3 only QEMU itself can wake; the press then
            # reaches it once it is up.
            if name == "power":
                status = self.qmp.cmd("query-status").get("return", {}).get("status")
                if status == "suspended":
                    self.qmp.cmd("system_wakeup")
                    woke = "woke the guest from S3"
                    time.sleep(1.5)
                self.qmp.cmd("system_powerdown")
                time.sleep(0.08)
                continue
            # NAME:MS holds the keys that long; a chord with :MS presses its
            # keys in order and lets them go together. The ACPI button only
            # ever taps, so here power is the keyboard's power key (qcode
            # power, KEY_POWER), which the shell reads the same way.
            if ":" in name:
                keys, ms = name.rsplit(":", 1)
                codes = keys.split("+")
                for k in codes:
                    self._send([{"type": "key", "data": {"down": True, "key": {"type": "qcode", "data": k}}}])
                    time.sleep(0.03)
                time.sleep(max(0, int(ms)) / 1000)
                for k in reversed(codes):
                    self._send([{"type": "key", "data": {"down": False, "key": {"type": "qcode", "data": k}}}])
                time.sleep(0.08)
                continue
            combo = [{"type": "qcode", "data": k} for k in name.split("+")]
            self.qmp.cmd("send-key", keys=combo)
            time.sleep(0.08)
        return woke

    def type_text(self, text):
        shifted = {"!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7",
                   "*": "8", "(": "9", ")": "0", "_": "minus", "+": "equal", ":": "semicolon",
                   "?": "slash", '"': "apostrophe", "<": "comma", ">": "dot"}
        plain = {" ": "spc", "-": "minus", "=": "equal", ".": "dot", ",": "comma", "/": "slash",
                 ";": "semicolon", "'": "apostrophe", "\n": "ret"}
        for ch in text:
            if ch.isalpha() and ch.isupper():
                keys = ["shift", ch.lower()]
            elif ch in shifted:
                keys = ["shift", shifted[ch]]
            elif ch in plain:
                keys = [plain[ch]]
            else:
                keys = [ch]
            self.qmp.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in keys])
            time.sleep(0.06)

    def shot(self, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        ppm = path + ".ppm"
        res = self.qmp.cmd("screendump", filename=ppm, timeout=15)
        if "error" in res:
            return res["error"]["desc"]
        for _ in range(50):
            if os.path.exists(ppm) and os.path.getsize(ppm) > 0:
                break
            time.sleep(0.1)
        subprocess.run(["convert", ppm, path], check=True)
        os.remove(ppm)
        return f"saved {path}"

    def sh(self, command, timeout):
        b64 = base64.b64encode(command.encode()).decode()
        marker = f"EMU-END-{time.monotonic_ns()}"
        # Drop anything the console printed since the last command (login
        # echoes, kernel messages) so it does not end up in this output.
        self.serial.sock.settimeout(0.2)
        try:
            while self.serial.sock.recv(65536):
                pass
        except socket.timeout:
            pass
        finally:
            self.serial.sock.settimeout(1.0)
        self.serial.buf = ""
        # The status is saved before the echoes: $? after them would always be
        # 0, and every failing guest command would look like a success.
        self.serial.send(f"echo {b64} | base64 -d > /tmp/emu-cmd.sh; sh /tmp/emu-cmd.sh 2>&1; "
                         f"emu_rc=$?; echo; echo {marker} $emu_rc")
        out = self.serial.expect(rf"{marker} (\d+)", timeout)
        self.serial.expect(re.escape(PROMPT), 10)
        body, code = out.rsplit(marker, 1)
        return body.replace("\r", "").strip("\n"), int(code.strip())

    def user_sh(self, command, timeout):
        wrapped = (
            "uid=$(id -u {u}); "
            "export XDG_RUNTIME_DIR=/run/user/$uid; "
            "export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus; "
            "export WAYLAND_DISPLAY=$(basename $(ls /run/user/$uid/wayland-? 2>/dev/null | head -1)); "
            "export HOME=/home/{u} USER={u} LOGNAME={u}; "
            "cd /home/{u}; "
            "runuser -u {u} --preserve-environment -- sh -c {cmd}"
        ).format(u=self.args.user, cmd=shell_quote(command))
        return self.sh(wrapped, timeout)

    def push(self, local, remote):
        """Copies a file or folder into the guest over the serial console
        (the guest has no shared folder). Slow, so meant for source files."""
        data = subprocess.run(["tar", "-C", os.path.dirname(local), "-czf", "-",
                               os.path.basename(local)], check=True, capture_output=True).stdout
        b64 = base64.b64encode(data).decode()
        self.sh(f"rm -f /tmp/emu-push.b64; mkdir -p {shell_quote(remote)}", 30)
        for i in range(0, len(b64), 3000):
            self.serial.send(f"printf %s {b64[i:i + 3000]} >> /tmp/emu-push.b64")
            self.serial.expect(re.escape(PROMPT), 30)
        return self.sh(f"base64 -d /tmp/emu-push.b64 | tar -xzf - -C {shell_quote(remote)} "
                       f"&& echo pushed {len(data)} bytes", 60)

    def unlock(self):
        self.swipe(self.w / 2, self.h - 40, self.w / 2, self.h * 0.35, 350)
        time.sleep(1.2)
        self.type_text(self.args.pin)
        self.keys(["ret"])

    def handle(self, req):
        op = req["op"]
        if op == "status":
            return {"ok": True, "out": self.state}
        if op == "stop":
            try:
                self.qmp.cmd("quit")
            except Exception:  # noqa: BLE001 - QEMU may already be gone
                pass
            threading.Timer(0.5, lambda: os._exit(0)).start()
            return {"ok": True, "out": "stopping"}
        if op == "reboot":
            # Changes made in the guest survive this (QEMU keeps its
            # snapshot until it exits), so it is how to restart the session
            # cleanly with a changed configuration.
            with self.lock:
                self.ready.clear()
                self.state = "rebooting"
                self.serial.send("systemctl reboot")
                time.sleep(3)
                self.serial.buf = ""
            threading.Thread(target=self._relogin, daemon=True).start()
            return {"ok": True, "out": "rebooting"}
        if op == "relogin":
            # The guest restarts by itself (an update's health check
            # failing, a panic): log in again once it is back.
            with self.lock:
                self.ready.clear()
                self.state = "waiting for the guest to restart"
                self.serial.buf = ""
            threading.Thread(target=self._relogin, daemon=True).start()
            return {"ok": True, "out": "waiting"}
        if not self.ready.wait(req.get("wait", 0) or 0.001) and op != "shot":
            return {"ok": False, "out": f"guest not ready ({self.state})"}
        with self.lock:
            if op == "tap":
                self.tap(req["x"], req["y"], req.get("count", 1))
            elif op == "swipe":
                self.swipe(req["x1"], req["y1"], req["x2"], req["y2"], req["ms"])
            elif op == "path":
                self.path(req["points"], req["ms"])
            elif op == "key":
                return {"ok": True, "out": self.keys(req["keys"])}
            elif op == "type":
                self.type_text(req["text"])
            elif op == "shot":
                return {"ok": True, "out": self.shot(req["path"])}
            elif op == "unlock":
                self.unlock()
            elif op == "wait":
                pass
            elif op == "push":
                out, code = self.push(req["local"], req["remote"])
                return {"ok": code == 0, "out": out, "code": code}
            elif op in ("sh", "user"):
                fn = self.sh if op == "sh" else self.user_sh
                out, code = fn(req["cmd"], req.get("timeout", 120))
                return {"ok": code == 0, "out": out, "code": code}
            else:
                return {"ok": False, "out": f"unknown op {op}"}
        return {"ok": True, "out": ""}


def shell_quote(s):
    return "'" + s.replace("'", "'\"'\"'") + "'"


def serve(args):
    guest = Guest(args)
    if os.path.exists(CTL):
        os.remove(CTL)
    os.makedirs(RUN, exist_ok=True)
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(CTL)
    srv.listen(8)

    def boot():
        try:
            guest.boot()
        except Exception as e:  # noqa: BLE001 - report and keep the window up
            guest.state = f"boot failed: {type(e).__name__}: {e}"
            print(f"emu: {guest.state}", flush=True)

    threading.Thread(target=boot, daemon=True).start()

    def client(conn):
        with conn:
            data = b""
            while not data.endswith(b"\n"):
                chunk = conn.recv(65536)
                if not chunk:
                    return
                data += chunk
            try:
                reply = guest.handle(json.loads(data))
            except Exception as e:  # noqa: BLE001 - one bad request must not kill the server
                reply = {"ok": False, "out": f"{type(e).__name__}: {e}"}
            conn.sendall((json.dumps(reply) + "\n").encode())

    def watch_qemu():
        while not hasattr(guest, "proc"):
            time.sleep(0.2)
        guest.proc.wait()
        print("emu: QEMU exited", flush=True)
        os._exit(0)

    threading.Thread(target=watch_qemu, daemon=True).start()
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=client, args=(conn,), daemon=True).start()


def request(req, timeout):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(CTL)
    except OSError:
        print("emu: not running (start it with tools/emu.sh start)", file=sys.stderr)
        sys.exit(2)
    s.sendall((json.dumps(req) + "\n").encode())
    data = b""
    while not data.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    reply = json.loads(data)
    if reply.get("out"):
        print(reply["out"])
    return 0 if reply.get("ok") else (reply.get("code") or 1)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve")
    s.add_argument("--image", required=True)
    s.add_argument("--arch", default="amd64")
    s.add_argument("--screen", default="440x956")
    s.add_argument("--user", default="wild")
    s.add_argument("--pin", default="123456")
    s.add_argument("--headless", action="store_true")
    s.add_argument("--persist", action="store_true")
    sub.add_parser("status")
    w = sub.add_parser("wait")
    w.add_argument("--timeout", type=int, default=300)
    t = sub.add_parser("tap")
    t.add_argument("x", type=float)
    t.add_argument("y", type=float)
    t.add_argument("--count", type=int, default=1, help="2 for a double tap")
    sw = sub.add_parser("swipe")
    for n in ("x1", "y1", "x2", "y2"):
        sw.add_argument(n, type=float)
    sw.add_argument("--ms", type=int, default=300)
    pa = sub.add_parser("path")
    pa.add_argument("points", type=float, nargs="+")
    pa.add_argument("--ms", type=int, default=600)
    k = sub.add_parser("key")
    k.add_argument("keys", nargs="+")
    ty = sub.add_parser("type")
    ty.add_argument("text")
    sh = sub.add_parser("shot")
    sh.add_argument("path")
    for name in ("sh", "user"):
        c = sub.add_parser(name)
        c.add_argument("command")
        c.add_argument("--timeout", type=int, default=120)
    sub.add_parser("unlock")
    sub.add_parser("reboot")
    sub.add_parser("relogin")
    pu = sub.add_parser("push")
    pu.add_argument("local")
    pu.add_argument("remote")
    sub.add_parser("stop")
    a = ap.parse_args()

    if a.cmd == "serve":
        serve(a)
        return 0
    if a.cmd == "wait":
        return request({"op": "wait", "wait": a.timeout}, a.timeout + 10)
    req = {"op": a.cmd}
    if a.cmd == "tap":
        req.update(x=a.x, y=a.y, count=a.count)
    elif a.cmd == "swipe":
        req.update(x1=a.x1, y1=a.y1, x2=a.x2, y2=a.y2, ms=a.ms)
    elif a.cmd == "path":
        req.update(points=a.points, ms=a.ms)
    elif a.cmd == "key":
        req.update(keys=a.keys)
    elif a.cmd == "type":
        req.update(text=a.text)
    elif a.cmd == "shot":
        req.update(path=os.path.abspath(a.path))
    elif a.cmd == "push":
        req.update(local=os.path.abspath(a.local).rstrip("/"), remote=a.remote)
    elif a.cmd in ("sh", "user"):
        req.update(cmd=a.command, timeout=a.timeout)
    return request(req, getattr(a, "timeout", 60) + 30)


if __name__ == "__main__":
    sys.exit(main())
