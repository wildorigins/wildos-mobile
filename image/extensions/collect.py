#!/usr/bin/python3
"""What installing a system extension's packages changed (image/scripts/
extension-install.sh), run inside the copy of the release's system.

    collect.py snapshot STATE.json
    collect.py collect STATE.json OUT NAME

collect copies every file, link and folder the install added under /usr
into OUT, with owners and modes, writes the extension-release file that
ties OUT to this release, and lists it all in OUT.files. It fails when a
file of the system's own was changed or deleted, apart from the caches
package triggers write again (below), which the extension leaves out:
the system's own copies stay in use under it.
"""
import json
import os
import shutil
import stat
import sys

ROOTS = ("/usr", "/etc")
SKIP = ("/usr/share/factory",)

# Rebuilt by triggers for every package that adds to them. Shadowing them
# would freeze the system's copy at this release, so they are left out.
CACHES = (
    "/usr/share/icons/hicolor/icon-theme.cache",
    "/usr/share/applications/mimeinfo.cache",
    "/usr/share/glib-2.0/schemas/gschemas.compiled",
    "/usr/share/mime/",
    "/usr/lib/aarch64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache",
    "/usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache",
    "/usr/lib/aarch64-linux-gnu/gio/modules/giomodule.cache",
    "/usr/lib/x86_64-linux-gnu/gio/modules/giomodule.cache",
)

# /etc is not part of an extension. What the packages put there is listed
# for review; Waydroid needs none of it (its LXC configuration is made in
# /var/lib/waydroid by waydroid init).
ETC_IGNORED = ("/etc/apt/", "/etc/ld.so.cache", "/etc/systemd/system/", "/etc/alternatives/")


def walk():
    seen = {}
    for root in ROOTS:
        for dirpath, dirnames, filenames in os.walk(root):
            if dirpath.startswith(SKIP):
                dirnames[:] = []
                continue
            for n in dirnames + filenames:
                p = os.path.join(dirpath, n)
                if p.startswith(SKIP):
                    continue
                st = os.lstat(p)
                kind = "d" if stat.S_ISDIR(st.st_mode) else "l" if stat.S_ISLNK(st.st_mode) else "f"
                entry = [kind, st.st_mode, st.st_uid, st.st_gid]
                if kind == "f":
                    entry += [st.st_size, st.st_mtime_ns, st.st_ino]
                elif kind == "l":
                    entry += [os.readlink(p)]
                seen[p] = entry
    return seen


def copy_meta(src, dst):
    st = os.lstat(src)
    os.lchown(dst, st.st_uid, st.st_gid)
    if not stat.S_ISLNK(st.st_mode):
        os.chmod(dst, stat.S_IMODE(st.st_mode))


def ensure_parents(path, out):
    parent = os.path.dirname(path)
    if parent in ("", "/"):
        return
    dst = out + parent
    if os.path.isdir(dst):
        return
    ensure_parents(parent, out)
    os.mkdir(dst)
    copy_meta(parent, dst)


def collect(state, out, name):
    with open(state) as f:
        before = json.load(f)
    after = walk()
    added, changed, deleted, caches, etc = [], [], [], [], []
    for p, e in after.items():
        old = before.get(p)
        if p.startswith("/etc/"):
            if old != e and e[0] != "d" and not p.startswith(ETC_IGNORED):
                etc.append(p)
            continue
        if old is None:
            added.append(p)
        elif old != e and not (e[0] == "d" and old[:4] == e[:4]):
            (caches if p.startswith(CACHES) else changed).append(p)
    for p in before:
        if p not in after and not p.startswith("/etc/"):
            (caches if p.startswith(CACHES) else deleted).append(p)
    if changed or deleted:
        for p in changed:
            print("changed:", p, file=sys.stderr)
        for p in deleted:
            print("deleted:", p, file=sys.stderr)
        sys.exit("extension %s: the install changed the system's own files (above)" % name)

    if os.path.exists(out):
        shutil.rmtree(out)
    os.makedirs(out)
    os.chmod(out, 0o755)
    for p in sorted(added):
        ensure_parents(p, out)
        dst = out + p
        st = os.lstat(p)
        if stat.S_ISDIR(st.st_mode):
            if not os.path.isdir(dst):
                os.mkdir(dst)
        elif stat.S_ISLNK(st.st_mode):
            os.symlink(os.readlink(p), dst)
        elif stat.S_ISREG(st.st_mode):
            shutil.copyfile(p, dst)
            os.utime(dst, ns=(st.st_mtime_ns, st.st_mtime_ns))
        else:
            sys.exit("extension %s: %s is neither a file, a link nor a folder" % (name, p))
        copy_meta(p, dst)

    # Merged only over the release it was built from: ID and VERSION_ID as
    # systemd-sysext checks them, and SYSEXT_LEVEL when the system has
    # one; wild-update also checks WILDOS_IMAGE_VERSION before it links the
    # image (docs/android-apps.md).
    rel = {}
    with open("/usr/lib/os-release") as f:
        for line in f:
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1)
                rel[k] = v
    lines = ["ID=" + rel["ID"]]
    for k in ("VERSION_ID", "SYSEXT_LEVEL"):
        if k in rel:
            lines.append("%s=%s" % (k, rel[k]))
    lines += ["ARCHITECTURE=arm64" if os.uname().machine == "aarch64" else "ARCHITECTURE=x86-64",
              "EXTENSION_RELOAD_MANAGER=1",
              "WILDOS_IMAGE_ID=" + rel.get("IMAGE_ID", ""),
              "WILDOS_IMAGE_VERSION=" + rel.get("IMAGE_VERSION", "")]
    d = out + "/usr/lib/extension-release.d"
    os.makedirs(d, exist_ok=True)
    with open(d + "/extension-release.wildos-" + name, "w") as f:
        f.write("\n".join(lines) + "\n")

    with open(out + ".files", "w") as f:
        for p in sorted(added):
            e = after[p]
            f.write("%s %s%s\n" % (e[0], p, " %d" % e[4] if e[0] == "f" else ""))
        for p in sorted(caches):
            f.write("# cache left to the system: %s\n" % p)
        for p in sorted(etc):
            f.write("# in /etc, not in the extension: %s\n" % p)
    print("extension %s: %d paths added, %d caches left out, %d files in /etc not carried"
          % (name, len(added), len(caches), len(etc)))


def main():
    if sys.argv[1:2] == ["snapshot"] and len(sys.argv) == 3:
        with open(sys.argv[2], "w") as f:
            json.dump(walk(), f)
    elif sys.argv[1:2] == ["collect"] and len(sys.argv) == 5:
        collect(*sys.argv[2:])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
