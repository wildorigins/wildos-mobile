# Releasing Wild OS Mobile

A release is one signed system image for one device, published to that
device's update directory (docs/updates.md). Releases go out when they are
ready; there is no schedule. Every phone on an earlier release can be
offered it, and every phone that takes it can be returned to the release it
had by its bootloader, at any start, without warning. That is why the
rollback rule comes first.

## The rollback rule

**Data and settings written by version N must stay readable by version
N-1** (D76). After an update, the first start of N can fail its health
check after N has already written to the data partition; the phone then
runs N-1 on what N left.

- A change to a file format, a database schema, a settings key or a state
  directory ships in two releases: first a release that reads the new form
  and keeps writing the old one, then (once that release is the oldest a
  phone can roll back to) the release that writes the new form.
- Never delete or rename state on upgrade. Add new keys and files beside
  the old ones; remove the old ones a release later.
- A migration that cannot be made readable by N-1 needs its own decision
  in docs/decisions.md and a rollback test in the emulator.
- New system users and groups come with sysusers.d, so a rollback leaves
  harmless extra entries rather than missing ones.
- Changes to the data partition itself (LUKS header, filesystem features,
  the layout under /var/lib/wildos) follow the same rule: N-1's initramfs
  must open, check and mount what N's created.

## Checklist

Before building:

- [ ] Every change since the last release is in the changelog of its
      package with a new version (D61), and the release notes are written:
      plain words, what a person notices, one line each, no package names.
- [ ] Anything that changes state on the data partition follows the
      rollback rule above. If unsure, it waits a release.
- [ ] Nothing new writes into /etc where a drop-in under /usr would do
      (/etc changes made by the phone shadow later defaults).
- [ ] The device's system image still fits its slot with room for growth
      (tools/wild-release stops the build when it does not; on the 6T the
      slot is 2998927360 bytes).

Build and test:

- [ ] `ci/pipeline.sh` passes (lint, every package builds).
- [ ] The image builds: `tools/build.sh -d DEVICE -o build/release-DEVICE
      --version VERSION packages image`. VERSION sorts after every release
      already published (the default, the UTC time `YYYY.MM.DD.HHMM`, does).
- [ ] The system extensions build for it, signed with the same keys as
      the image: `tools/build.sh -d DEVICE -o build/release-DEVICE
      --version VERSION packages -- libglibutil libgbinder python-gbinder
      waydroid wildos-android` (once; they change rarely), then
      `tools/build.sh -d DEVICE -o build/release-DEVICE --version VERSION
      extension`. Each is built over that release's own system and merges
      over no other, so a release without them leaves every phone that has
      Android apps without them after the update (docs/android-apps.md).
- [ ] The emulator suites pass on it: `tools/emu.sh test` with
      `WILDOS_EMU_IMAGE` pointing at the new image.
- [ ] The update path passes from the previous release:
      `tests/emu/system-update.py --b build/release-DEVICE/release/VERSION`
      on a guest started from the previous release's disk image. It also
      checks the rollback, so a release whose first start fails is shown to
      return to the one before.
- [ ] Rollback to the previous release: boot the new release, use it (Wi-Fi
      joined, an app installed, a setting changed, a PIN change), then make
      the previous slot active and restart (`/usr/lib/wildos/update/slot
      set-active OTHER`). The previous release must start and find
      everything as it was.
- [ ] On a 6T: the steps in devices/oneplus-fajita/README.md, "To test on
      the 6T", for any release that changes the kernel, the boot image, the
      initramfs or the update tools.
- [ ] The download size from the previous release (printed by `publish`,
      `download` in index.json) is what the change explains. A small change
      that downloads hundreds of megabytes means something in the image is
      not reproducible; find it before publishing.

Sign and publish:

- [ ] A person with the release signing key signs the tested artifacts
      (`tools/wild-release image --keys` on the release machine, with the
      key on its hardware token). CI never holds the release key; the
      development keys in build/keys sign nothing that leaves the
      building.
- [ ] `tools/wild-release publish --repo DIR --release RELEASE_DIR --notes
      ...` adds it to the update directory and signs a new index. It also
      copies the release's extensions to extensions/VERSION/ there
      (ci/updates/publish-r2.sh uploads them with the bundle).
- [ ] Nothing was built with `WILDOS_DEV_IMAGE=1` (wild-release refuses a phone
      image with the development flag, which opens a root shell over USB).
- [ ] Upload the directory as it is (index.json and index.json.p7s last, so
      a phone never sees an index naming a bundle that is not there yet).
- [ ] Check from a phone, or the emulator pointed at the real server, that
      Settings offers it with the right size and notes.

After:

- [ ] Watch for reports of phones back on the previous release (Settings
      says so on the phone). One is a bug to fix before the next release.
- [ ] A release is never changed or removed once published. A bad release
      is followed by a fixed one with a higher version.
