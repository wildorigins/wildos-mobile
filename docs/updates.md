# System updates

Wild OS Mobile updates the way Android and ChromeOS do: the whole system is
one image that we build, test and sign, and a phone only ever runs an image
exactly as we published it. There is no package manager on the phone. Apps
are separate and update through the Store (docs/platform.md).

- The system is **read-only** (`/usr`, erofs), checked block by block by
  **dm-verity**, so a changed byte stops it from starting.
- There are **two slots** for it (and for the boot image), A and B. An
  update is written into the slot that is not running, in the background,
  while the phone is in use. The next restart runs it.
- If the new system does not come up **healthy**, the bootloader starts
  the previous one again by itself. Nothing on the phone is lost either way.
- The phone's own state (accounts, apps, settings, files, logs) lives on the
  **encrypted data partition**, apart from the system, so an update never
  touches it and a rollback finds it as it was.

Decisions: D72 to D78 in docs/decisions.md. Releasing: docs/releasing.md.

## Layout

The same partitions, under the same names, on the OnePlus 6T and on the
virtual phones (the qemu devices copy the 6T's table, Qualcomm's partition
types included, so the emulator runs the phone's update path):

| Partition | 6T | qemu-x86 | Holds |
|---|---|---|---|
| `boot_a`, `boot_b` | 64 MiB each | 64 MiB each | Android boot image: kernel, initramfs, command line (with the system image's root hash) |
| `system_a`, `system_b` | 2.79 GiB each (2998927360 bytes) | 2.5 GiB each | the system image: erofs, then its dm-verity hash tree |
| `userdata` | the rest (about 110 GiB on a 128 GB phone) | the rest (10.6 GB) | LUKS2, ext4: the root filesystem, with /etc's changes, /var and /home |

The slot state lives where Qualcomm's bootloader (ABL) keeps it: GPT
attribute bits 48 to 55 of `boot_a` and `boot_b` (priority, active, tries
left, successful, unbootable). The device mapping, sources and what is still
to be checked on the phone are in devices/oneplus-fajita/README.md.

## Start-up

1. **Bootloader.** On the 6T, ABL picks the active slot. A slot that is not
   marked successful spends a try; with none left it is marked unbootable
   and ABL starts the other slot, if that one is marked successful. It
   appends `androidboot.slot_suffix=_a` (or `_b`). On the virtual phones the
   same rules run in a small bootloader QEMU starts as its kernel
   (image/qemu-bootloader): it also checks the boot image's signature, as a
   locked phone checks vbmeta, and hands over with kexec.
2. **Initramfs, before the root** (`init-premount/wildos-data`). If
   `userdata` has no LUKS header (a new phone, or after Erase all data) the
   unlock screen asks for a new PIN twice, and the partition is encrypted
   (LUKS2, argon2id at the device's fixed cost) and formatted. Otherwise
   cryptroot shows the unlock screen as before.
3. **Initramfs, after the root** (`local-bottom/wildos-system`). The data
   partition is the root. The slot's system partition is opened with
   dm-verity against the root hash on the command line and mounted on
   `/usr`. The data partition's top level gets its mount points and the
   merged-/usr links (`/bin` to `usr/bin` and so on). `/etc` is mounted as
   an overlay: the image's defaults underneath, this phone's own changes on
   top. On first start, and whenever the system version changes, state the
   image brings is added (below).
4. **systemd** starts as usual. `wildos-update-state.service` records which
   version started; on the first start of a new slot,
   `wildos-boot-health.service` decides whether it is healthy.

### /usr, /etc, /var, /home

`/usr` is the system image. The image build moves the built tree's `/etc`,
`/var`, `/home` and `/root` into `/usr/share/factory` (image/scripts/seal.sh),
so the image carries the state a phone starts from.

`/etc` is an overlay with `/usr/share/factory/etc` as its lower layer and
`/var/lib/wildos/etc/upper` on the data partition as the upper one.
Whatever the phone writes in /etc (its machine id, NetworkManager's Wi-Fi
networks, the user's PIN in /etc/shadow, Settings' switches) lands in the
upper layer; everything it never changed comes from the running image, so a
new release's defaults take effect without any merging. A file the phone
has changed keeps the phone's copy over a newer default: our own defaults
therefore live under /usr wherever the program allows it (systemd and
NetworkManager drop-ins in /usr/lib), and /etc is for what the phone itself
writes.

`/var` and `/home` are ordinary directories on the data partition. On first
start they are copied from the factory state. When the version changes,
directories and files a new image brings are added (`cp -an`: nothing the
phone has is replaced), and `/var/lib/dpkg` is replaced, because it
describes the image, not the phone. systemd-tmpfiles creates the rest at
every start, as usual.

**Factory reset** (`/usr/lib/wildos/update/factory-reset`, through the
Settings helper): the data partition's LUKS header and key slots are
destroyed (`cryptsetup erase`, then `wipefs`) and the phone restarts.
Without its key nothing on the partition can be read again; the
initramfs finds no header and sets the phone up as on its first start. The
system slots are not touched.

### One PIN

The phone asks for its PIN once per start, as Android and iOS do. The disk
PIN and the lock screen PIN are the same PIN:

- On the first start the initramfs (wildos-data) leaves the PIN just chosen
  in `/run/wildos/new-pin`, and `wildos-pin-sync.service` makes it the
  account's password before the session starts, then deletes it.
- On every start the same unit gives the shell a token
  (`/run/wildos/start-unlocked`), as the PIN has just opened the data
  partition. It is root's, in a directory only root can write to, so a
  program running as the user cannot make one; the shell only honours one
  that is. The shell starts unlocked and counts the disk PIN as the PIN
  typed (fingerprint unlock is allowed straight away).
  `wild-boot-handover.service` (wild-shell) deletes the token once the
  first shell's start-up window is on screen, or after a minute, so a
  shell that restarts later starts locked. greetd runs the session that
  follows the disk unlock once per start (`/run/greetd.run`).
- Change PIN in Settings changes the disk key first (helper `disk-pin`,
  `cryptsetup luksChangeKey`, which proves the old PIN), then the account
  password, then the keyring. If the account password cannot be changed,
  the disk key goes back to the old PIN.

The keyring opens with the PIN at the first lock screen unlock, so after a
start it stays closed until the phone has been locked once. Next: a key held
by the secure element (Titan M2 on the Pixel 6), which makes the PIN on its
own worthless away from the phone.

## Updates

### What is published

A release is two images and a signed bundle (tools/wild-release `image`):

- `system.img`: the erofs image with its dm-verity hash tree after it. The
  salt is fixed per device, so an unchanged block has an unchanged hash
  block in the tree.
- `boot.img`: the Android boot image (header version 0, as Mobian and
  postmarketOS build them for the 6T) with the kernel command line holding
  `wildos.usrhash` and `wildos.usrsize`, and a signature footer.
- `wildos-mobile-DEVICE-VERSION.raucb`: a RAUC bundle in the `verity`
  format holding both images, signed (CMS) with the update signing key,
  with a block hash index for each image (`adaptive=block-hash-index`).

The update directory for a device (tools/wild-release `publish`) is static
files that any web host serves:

```
qemu-x86/
  index.json         every release: version, bundle, size, plain-language
                     notes, and the download size from each earlier release
  index.json.p7s     CMS signature of index.json by the update signing key
  bundles/*.raucb
  meta/*.blocks      block hashes, for working out later download sizes
```

Releases go out as and when they are ready; there is no schedule. CI
publishes after the image tests pass (ci/stages/release.sh).

### On the phone

`wild-update` (wildos-mobile-update) does the work as root; Settings shows
it through `/run/wildos-update/status.json` and asks for it through the
Settings helper.

1. **Check** (`wildos-update-check.timer`, daily, or Check now): fetch
   `index.json` and its signature, verify it against the keyring in the
   image, refuse an index older than the last one seen (so a mirror cannot
   hold back a fix by serving an old index) or one for another device, and
   offer the newest release newer than the running one. A release that
   failed to start on this phone is not offered again.
2. **Download** (Download in Settings, or overnight): the index is checked
   again first, so the release installed is the one the server offers now
   and never an offer kept from an earlier check. The phone is kept from
   sleeping (a logind block) until the install ends. Then the download
   happens ahead of RAUC (lib/bundlefetch.py, "Downloads" below), `rauc
   info` confirms the bundle is the release the index offers, and `rauc
   install` streams it from a server on 127.0.0.1 into the other slot.
   RAUC checks the bundle's signature and its verity hash tree as it reads,
   and with the block hash index it takes only the blocks the phone does
   not already have in either slot. The download runs as a system service
   at idle I/O priority, so it carries on with Settings closed. RAUC then
   makes the other slot active with one try.
3. **Restart to update.** Any restart from then on starts the new slot.
4. **Health and marking.** `wildos-boot-health.service` runs on the first
   start of a slot that is not yet successful, ordered before
   `boot-complete.target`; `wildos-boot-good.service` runs after that target
   and marks the slot good through RAUC (`rauc status mark-good`), which sets
   the successful bit. If the health check fails, the unit restarts the
   phone (`FailureAction=reboot`); the slot has no tries left, the
   bootloader marks it unbootable and returns to the previous slot, and
   Settings says so. When the other slot is not good either (right after an
   install, both slots hold the same new system), there is nothing to return
   to: the check is skipped and the slot kept, so a bad first start shows on
   screen and in the journal instead of ending in fastboot.

**Healthy** means all of these at once, unchanged for 20 seconds, within 240
seconds of power on: D-Bus, logind, polkit, NetworkManager and greetd are
running; the phone's user is logged in with the compositor running; the
shell's unit is active, has not restarted three times, and has written its
state file for wildos-perfd since it started (it does that once its first
frame is up). A shell that fails or restarts three times, or a session that
ends, fails the check at once.

**Overnight** (Install overnight in Settings): `wildos-update-night.timer`
runs every half hour from 01:00 to 05:00. With the setting on and the phone
charging, it checks, downloads if needed and, when the screen is off,
restarts into the update.

### Downloads

RAUC streams a bundle through the kernel's network block device and asks
for one 4 KiB block at a time, waiting for each answer before the next.
From a phone to dl.wildos.io (R2, which Cloudflare cannot cache at 1.1 GB)
an answer takes 100 to 500 ms however small, so streaming straight from
the server moved about 2 MB a minute: a 45 MB update took half an hour,
with Settings stuck on RAUC's 43% ("Copying image") all along.

So `wild-update` works out first which blocks RAUC will read, then fetches
them in a few large requests over eight connections:

1. Fetch the signature (the last 64 KiB) and check it against the keyring;
   from the signed manifest, where the squashfs ends and the dm-verity
   tree starts. Fetch the squashfs superblock and tables and every file in
   it but the images (the manifest, the block hash indexes).
2. Meanwhile hash both slots as RAUC does (sha256 of each 4 KiB, about ten
   seconds a slot on the 6T).
3. Walk the new image's block hash index in RAUC's order
   (copy_block_hash_index_image_to_dev, RAUC 1.13): a block that is zero,
   already written, still in the target slot further on, or anywhere in the
   running slot needs no download; for the others, the squashfs block
   holding it and the one after (the kernel reads one block ahead),
   rounded out to whole 4 KiB bundle blocks. The dm-verity tree comes whole
   (under 1% of the bundle), since dm-verity prefetches its hash blocks
   256 KiB at a time.
4. Fetch all of it into a sparse copy of the bundle in
   `/var/lib/wildos-update/download/`, with the ranges held beside it, so a
   restart or a dropped connection carries on where it stopped. Settings
   shows the bytes fetched against the plan.
5. Write the running slot's hashes where RAUC looks for its block hash
   index, so RAUC does not hash it again.
6. `rauc install http://127.0.0.1:PORT/...`: the local server answers from
   the copy, and fetches from the real server whatever the plan missed (the
   kernel probes a few blocks when the bundle is mounted), 256 KiB at a
   time. Every block is checked against the signed verity root either way,
   so a wrong plan costs time, never a broken install.

From the 6T on Wi-Fi, 2026.12.18.1204 to 2026.12.19.1147: hashing a slot
takes about 10 s, the fetch 46 MB in 156 requests in 10 s (54 MB with the
read-ahead blocks and the whole tree, in as many requests). A real RAUC
install on the phone through the local server, into loop devices, wrote
both images byte for byte (tests/updates/rauc-stream-test.py).

RAUC still reads the bundle one 4 KiB block at a time, now from 127.0.0.1:
about 9,000 reads for that update. The local server turns off Nagle's
algorithm, since otherwise each answer's body waited for RAUC's delayed ACK,
40 ms a read or six minutes an update. The kernel's read-ahead still asks
for about 45 blocks the plan leaves out (the block after a run of blocks it
read, a few probes when the bundle is mounted); fetching one more block at
the end of every run does not help, the kernel just reads one further.

If any of this fails (an unknown bundle layout, a slot it
cannot read), `wild-update` streams from the real server as before, and
Settings follows the bytes the network block device has read instead of
RAUC's percentage.

### From an app: check --json and apply

`/usr/bin/wild-update` also runs as the phone's user, for Settings and any
other front end:

- `wild-update check --json` fetches and verifies the index exactly as the
  root check does, but records nothing (the user may not write the state,
  and a check they start must not move the replay guard). It prints one
  JSON object and exits 1 on an error:

  ```json
  {"status": "available", "state": "available",
   "current": "2026.11.22.1", "latest": "2026.11.28.1",
   "notes": ["What changed, in plain words"], "error": "",
   "updates": [{"version": "2026.11.28.1", "size": 51012345,
                "full_size": 967000000, "notes": ["..."], "published": 1795000000}],
   "ready": false, "checked": 1795001234}
  ```

  `status` (and `state`, the same) is `up-to-date`, `available` or
  `error`; with `error`, `error` says why in words: no update server set,
  the server unreachable, an index not signed by Wild OS, one for another
  device or older than the last one seen.
- `wild-update apply` asks polkit for `org.wildos.update` (no password for
  the person at the phone, packages/wildos-mobile-base's
  49-wildos-apps.rules) and runs `wildos-update-download.service`, so the
  download goes on if the app closes. It exits 0 once the release is in
  the other slot, or non-zero with the reason on the last line of
  standard error.

### The update server

Cloudflare R2, the bucket that already serves the desktop's downloads,
behind `https://dl.wildos.io/`: one directory per device under `mobile/`,
named as its compatible string without `wildos-mobile-`
(`https://dl.wildos.io/mobile/oneplus-fajita`). It serves range requests
(RAUC streams bundles in 4 KiB ranges). Each device's `device.conf` sets
`DEVICE_UPDATE_SERVER`, which the image stamps into `update.conf`.

`ci/updates/publish-r2.sh DEVICE RELEASE_DIR NOTES` publishes a release:
it adds it to a local mirror (`build/updates-site/DEVICE`, the source of
truth), signs a new index with the release keys and uploads bundles first,
the index last. It refuses the development keys. The R2 upload keys come
from `~/.secrets/cloudflare.env`, never the repo.

### Rollback safety

Data and settings written by version N must stay readable by version N-1,
because the bootloader can return a phone to N-1 at any start (D76). The
release checklist in docs/releasing.md enforces it.

## Integrity and keys

- **System image**: dm-verity with `restart_on_corruption`. A block that does
  not match restarts the phone; on a slot that has not started properly
  yet, that spends its try and the bootloader returns to the other slot.
  The root hash is on the boot image's command line.
- **Boot image**: on the virtual phones the bootloader verifies its
  signature with the public key built into it and refuses an image it
  cannot verify. On the 6T, an unlocked bootloader starts any boot image;
  relocking with our own AVB key is the matching step there (see
  devices/oneplus-fajita/README.md: possible on some bootloader versions,
  with a risk of bricking).
- **Bundles and the index**: CMS signatures by the update signing key,
  checked against `/usr/share/wildos/update/keyring.pem` in the image.

**Development keys** are made by the first image build
(`tools/wild-release keygen`) in `build/keys/`: `update-ca.key`/`.pem`, a
development certificate authority, and `update-signing.key`/`.pem`, the
signing key and its certificate. Git ignores `build/`. The image gets the
certificates only.

**Release keys** for the alpha were made on 2026-12-10 with
`tools/wild-release keygen --kind release --dir build/release-keys` and
kept as files on the release machine (`build/release-keys`, copied to
`~/.config/wildos-mobile/release-keys`). Images built with
`WILDOS_UPDATE_KEYS=build/release-keys` trust the release CA and are
signed with its signing key. Phones trust only the CA certificate, so the
private keys can move onto hardware tokens later without a change on any
phone. `WILDOS_KEYRING_KEYS=build/release-keys` alone builds a release
signed with the development keys that trusts the release CA: one ordinary
update moves a development phone over. Before a beta, the model below.

The model is the Store's
(docs/store-hosting.md, D79): an offline root that only certifies a
signing key, held the same way and made at the same kind of ceremony, so
there is one set of procedures for both. The system's keys are separate
from the Store's, because a system key can change everything on a phone.

- The release CA's private key is made and kept offline, on two hardware
  tokens (YubiKey 5 or a smart card HSM): one in a safe, one with a second
  person. It only ever signs signing certificates, at a ceremony with the
  steps written down and two people present (the steps in
  docs/store-hosting.md, "Making the keys").
- Signing keys live on a hardware token the release machine uses through
  PKCS#11 (`rauc bundle` and `openssl` both take `pkcs11:` key URIs,
  `RAUC_PKCS11_MODULE` and `RAUC_PKCS11_PIN`). Unlike the Store, whose
  signing key may be a CI secret, CI never holds a system signing key: it
  builds and tests, and a person signs the tested artifacts.
- Signing certificates are short-lived (a year). A compromised one is
  dropped by publishing a release whose keyring no longer trusts it; phones
  that miss that release still refuse anything the keyring does not trust.
- The 6T's AVB key (`avb_custom_key`), if relocking proves safe, is a
  separate key with the same handling.

## Download size

Measured in the emulator (qemu-x86, tests/emu/system-update.py, bytes the
update server sent, from its own log). The full bundle is 967 MB (a 908 MB
erofs system, its 7 MB hash tree, a 36 MB boot image).

| Update | What changed | Estimate in index.json | Downloaded | Share of the bundle |
|---|---|---|---|---|
| A to B | two of our packages (wild-settings, wildos-mobile-update) | 35.1 MB | 51.0 MB | 5.3% |
| A to B, earlier pair | the same, plus the initramfs | n/a | 63.7 MB | 6.6% |
| B to C | one file, but the whole system re-packed from an extracted tree | 20.6 MB | 39.1 MB | 4.0% |

The gap between the estimate and what was sent (about 16 MB) is RAUC's
own: the block hash index of the new images (32 bytes a block, 7 MB) and
the bundle's verity hash blocks for the parts read. RAUC fetches 4 KiB
ranges, so a download is thousands of small requests; any HTTP/1.1 host
with keep-alive serves that well, but the Python test server took 8
minutes for the 51 MB while ten emulators shared the machine.

What keeps updates small: erofs keeps unchanged files in unchanged 4 KiB
blocks wherever they move (RAUC finds blocks by hash, not position, and
looks in both slots); the dm-verity salt is fixed per device; the
initramfs is built with SOURCE_DATE_EPOCH; and the bundle stores the
already compressed images in uncompressed 4 KiB squashfs blocks.

Restart into a new system took 143 s from the Restart button to a serial
login, and the whole failed start of C to being back on B 508 s; both were
measured with the host overloaded and are not phone numbers. Unloaded, the
emulator starts in about 19 s (systemd-analyze: 16 s kernel and initramfs,
2.5 s user space) plus the bootloader's kexec; the 6T must be timed.

## Development images

The qemu devices' boot images carry `wildos.dev=1`. With it, the initramfs
mounts `/usr` as an overlay: the verified system image underneath and a
writable layer on the data partition, kept per version and slot
(`/var/lib/wildos/dev/usr-VERSION_SLOT`) and thrown away when a different
version starts. That is what `tools/emu.sh deploy` (dpkg into the running
guest) and `tools/emu.sh qml` write into. Phone images have it only when
built with `WILDOS_DEV_IMAGE=1`; `tools/wild-release` will not sign one with
the release keys or publish it, because on a phone the flag also opens a root
shell over USB before the PIN. On a locked phone the command line is part of
the signed boot image.

## Tools

```sh
tools/build.sh -d qemu-x86 -o build/x --version 2026.11.22.1 packages image
tools/wild-release publish --repo build/x/server/qemu-x86 \
    --release build/x/release/2026.11.22.1 --notes "What changed, in plain words"
tools/wild-release serve --repo build/x/server       # the emulator's 10.0.2.2:8780
```

`tests/emu/system-update.py` runs the whole cycle in the emulator (A, then B
through Settings, then a broken C that rolls back).

## Why RAUC, and not systemd-sysupdate

We looked at systemd-sysupdate first (systemd 257 in Trixie). It keeps each
slot's version in the GPT partition label, so it can only manage partitions
it may rename; the 6T's bootloader and fastboot find `boot_a` and `boot_b`
by name, so they cannot be renamed. It has no delta or chunked downloads,
and it knows nothing of Android slot bits. RAUC (1.13 in Trixie) writes
slots by device path, has a custom bootloader backend (ours drives the ABL
bits, through qbootctl on the 6T), streams bundles over HTTP, downloads only
the blocks a phone lacks, checks a signed dm-verity bundle as it reads,
and has a mark-good step for the health check. It is what Steam Deck and
many embedded Linux products ship.
