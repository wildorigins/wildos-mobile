#!/usr/bin/env python3
"""Checks wild-update's download step without a phone, RAUC or server
(packages/wildos-mobile-update/bin/wild-update):

- it checks the index again and installs what the server offers now, not an
  offer kept from an earlier check;
- the phone is kept awake (logind block) for the whole install;
- streaming progress follows the network block device's bytes, never goes
  back, and stops short of 100% until RAUC is done.

    tests/updates/wild-update-test.py
"""

import importlib.machinery
import importlib.util
import os
import sys
import tempfile

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PKG = os.path.join(REPO, "packages", "wildos-mobile-update")
os.environ["WILD_UPDATE_LIB"] = os.path.join(PKG, "lib")
loader = importlib.machinery.SourceFileLoader("wild_update", os.path.join(PKG, "bin", "wild-update"))
spec = importlib.util.spec_from_loader("wild_update", loader)
wu = importlib.util.module_from_spec(spec)
loader.exec_module(wu)

FAILED = []


def check(ok, what):
    print(("ok   " if ok else "FAIL ") + what, flush=True)
    if not ok:
        FAILED.append(what)


tmp = tempfile.mkdtemp(prefix="wild-update-test-")
wu.RUN = os.path.join(tmp, "run")
wu.VAR = os.path.join(tmp, "var")
wu.STATUS = os.path.join(wu.RUN, "status.json")
wu.STATE = os.path.join(wu.VAR, "state.json")
wu.SETTINGS = os.path.join(wu.VAR, "settings.json")
wu.INDEX_CACHE = os.path.join(wu.VAR, "index.json")
os.makedirs(wu.RUN)

events = []


class FakeLock:
    def __init__(self, why):
        self.why = why

    def __enter__(self):
        events.append("awake")
        return self

    def __exit__(self, *a):
        events.append("may sleep")
        return False


wu.SleepLock = FakeLock

u = wu.Updater()
u.version = "2026.12.18.1204"
u.current_slot = lambda: "a"
u.conf["SERVER"] = "https://example.invalid/oneplus-fajita"
stale = {"version": "2026.12.18.1727", "bundle": "bundles/old.raucb", "size": 1}
fresh = {"version": "2026.12.19.1147", "bundle": "bundles/new.raucb", "size": 2}
u.state = {"offer": stale, "state": "available"}
checked = []


def fake_check(quiet=False):
    checked.append(True)
    u.state["offer"] = fresh
    return fresh


def fake_install(offer, url):
    events.append("install " + offer["version"])
    events.append(url)
    return 0


u.check = fake_check
u.install = fake_install
rc = u.download()
check(rc == 0 and checked, "the download checks the index first")
check("install 2026.12.19.1147" in events and "install 2026.12.18.1727" not in events,
      "it installs the release offered now, not the one kept from before")
check("https://example.invalid/oneplus-fajita/bundles/new.raucb" in events, "from the offered bundle's URL")
check(events[0] == "awake" and events[-1] == "may sleep", "the phone is kept awake around the install")

events.clear()
u.check = lambda quiet=False: None
u.state = {"offer": stale, "state": "available", "error": "could not reach the update server"}
rc = u.download()
check(rc == 1 and not events, "a failed check installs nothing, not the old offer")

seen = []
reads = iter([0, 0, 50 << 20, 50 << 20, 100 << 20, 300 << 20])
wu.NbdProgress.read_bytes = staticmethod(lambda: next(reads))
w = wu.NbdProgress(seen.append, 100 << 20)
w.stop()
check(w.percent() == 2, "streaming progress starts near 0")
check(w.percent() == 48, "half the expected bytes is about half way")
check(w.seen(43) == 48, "RAUC's 43% does not pull the bar back")
check(w.percent() == 95, "it stops at 95% until RAUC says it is done")

print("failed: " + ", ".join(FAILED) if FAILED else "all passed")
sys.exit(1 if FAILED else 0)
