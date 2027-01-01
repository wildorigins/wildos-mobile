<p align="center">
  <img src="docs/readme/banner.png" alt="Wild OS Mobile: a lock screen and a home screen on two phones" width="100%">
</p>

<p align="center">
  <a href="https://wildos.io">Website</a> ·
  <a href="https://wildos.io/install/">Install</a> ·
  <a href="https://github.com/wildorigins/wildos-mobile/releases">Releases</a> ·
  <a href="docs/">Docs</a> ·
  <a href="https://github.com/wildorigins/wildos">Wild OS for PCs</a>
</p>

# Wild OS Mobile

A private, touch-first Linux phone system from the makers of
[Wild OS](https://wildos.io). Debian underneath, mainline Linux kernels, a
hardened base, our own shell and apps, and signed A/B updates that go back by
themselves if a new version doesn't start. No accounts, no telemetry, nothing
phones home.

> [!IMPORTANT]
> It's an alpha. It runs well enough to try, and it will have rough edges.
> Installing wipes the phone.

## Phones

| Phone | Install | Known issues |
|-------|---------|--------------|
| OnePlus 6T (`oneplus-fajita`) | [Web installer](https://wildos.io/install/) | Finds the mobile network but doesn't hold it yet: use Wi-Fi. A fix will come as an update. |
| Pixel 6 (`google-oriole`) | [Web installer](https://wildos.io/install/) | Calls and texts are untested. On IPv6-only networks (such as EE) apps that need IPv4 don't work over mobile data. |
| Pixel 3 XL (`google-crosshatch`) | Build it yourself (`tools/build.sh -d google-crosshatch image`) | Bring-up, not for daily use: it feels slow, the cameras have no autofocus, and calls, texts and mobile data are untested. See [devices/google-crosshatch/README.md](devices/google-crosshatch/README.md). |

The installer runs in Chrome, Edge or Brave on a computer, takes about 15
minutes and wipes the phone. It tells which phone is connected. The OnePlus 6,
Pixel 6 Pro and Pixel 6a look alike but can't run this release.

Releases are on the [Releases](https://github.com/wildorigins/wildos-mobile/releases)
page and at `https://dl.wildos.io/mobile/<phone>/`. Each one is signed, and
an installed phone updates itself from there.

## Using it

<p align="center">
  <img src="docs/readme/everyday.png" alt="The lock screen, the home screen, quick controls with notifications, and Settings" width="100%">
</p>

Swipe up on the lock screen and type your PIN. On the home bar, swipe up for
home and hold for recent apps. Pull down from the top left for notifications
and from the top right for quick controls. Settings has a search box at
the top.

The shell, the compositor and the keyboard are our own.

## Setting it up, and the Store

<p align="center">
  <img src="docs/readme/setup-store.png" alt="The first screen of setup, setting a PIN, Wi-Fi, and the Store" width="100%">
</p>

The first start asks for a language, a network and a PIN. Apps come from our own Store. Each one is built from
its source at an exact commit, tested on Wild OS and signed, and the listing
says what the app can use before you install it. There is no Flatpak on the
phone. Android apps are an optional install from the Store, through Waydroid.

These screens are from the design boards the shell is built to.

## Apps

<p align="center">
  <img src="docs/readme/apps.png" alt="Tellygram, Terminal, VPN and Authenticator" width="100%">
</p>

These four are screenshots of the current build.

| App | What it is |
|-----|------------|
| Tellygram | A Telegram client |
| Zignal | A client for the Signal network |
| Reel | YouTube without an account |
| Encore | YouTube Music without an account |
| Maps | Offline OpenStreetMap maps |
| Browser | A web browser with ad and tracker blocking built in |
| Terminal | bash and ssh, inside the app's own sandbox, with no root |
| VPN | Riseup, or any WireGuard or OpenVPN file |
| Authenticator | Sign-in codes, kept in an encrypted vault, with no network access |
| Voice Memos | Recordings |
| Calculator | A calculator |

Phone, Messages, Contacts, Camera, Photos, Files, Clock and Settings are part
of the system. Each Store app asks for the microphone, camera or location the
first time it needs them, and [apps/README.md](apps/README.md) lists what every
app is allowed to use.

## Privacy and security

The base is hardened with Kicksecure's security packages, AppArmor and
hardened_malloc in the services that face the network. The firewall turns away
incoming connections, USB data is blocked while the phone is locked, each
Wi-Fi network sees a different private address, and nothing pings a server in
the background. The phone's storage is encrypted with LUKS2 and argon2id.

What it doesn't do: most Linux-capable phones can't relock their bootloader
with custom keys, so there is no verified boot, and Wild OS Mobile leaves the
bootloader unlocked. Someone with the phone in their hands could tamper with it
below the system. It is hardened and private, and it is not GrapheneOS.
[docs/threat-model.md](docs/threat-model.md) has the honest current state.

## Updates

The system is read-only and arrives as one signed image, checked block by block
as it starts. An update is written to the other of two slots while you use the
phone and runs from the next restart. If it doesn't start properly, the phone
goes back to the version before by itself, and your files and settings are
kept apart from the system either way. Apps update through the Store.
[docs/updates.md](docs/updates.md) explains it in full.

## With a Wild OS PC

Phone link, which is experimental, pairs the phone with a Wild OS PC without a
cable and shows its battery, newest text and missed calls in a widget on the
PC.

## Building

A Linux machine, or Windows 11 with WSL2, with:

- bash and git
- Podman or Docker (the build script picks Podman if both are present)
- `/dev/kvm` for image builds (WSL2 on Windows 11 has it by default)
- about 25 GB free disk and 8 GB RAM

Everything else (debos, QEMU, the aarch64 firmware, linters, Debian packaging
tools) lives in the build container, so nothing is installed on the host.

On Windows, run every command below from a WSL2 shell inside this directory,
not from PowerShell or Git Bash.

## Build and run

```sh
tools/build.sh container     # build the build container (once, or after it changes)
tools/build.sh packages      # build our Debian packages into build/debs
tools/build.sh image         # build build/wildos-mobile-qemu-virt.img
tools/build.sh run           # boot it in a QEMU window
tools/build.sh test-boot     # boot headless and check it reaches the lock screen
```

The first `image` build takes about 20 minutes (it downloads and installs
around 1,000 packages for arm64 under emulation); the root filesystem is then
cached in `build/`, so later image builds take a couple of minutes. In QEMU the
lock screen is up about 40 seconds after power-on.

`tools/build.sh --help` lists every command and option.

Development images use PIN `123456` for the disk and for the lock screen
(user `wild`). They are for QEMU only.

What you see when it boots: black, the Wild OS start-up animation, the disk
unlock screen, the animation again while the phone starts, then the Wild OS
lock screen. In QEMU the unlock screen answers itself with the development PIN
after six seconds, because touch and keys do not reach it inside the VM yet
On the lock screen, swipe up (drag with the
mouse) and type the PIN.

`tools/build.sh packages` must run before `image`; the packages land in
`build/debs` and the image installs them. `tools/ui_tour.py` (run inside the
container) drives the shell and saves a screenshot of every screen.

## The emulator

`tools/emu.sh` runs the real x86 image (`qemu-x86`) under KVM, in a phone
shaped window, and can be driven from scripts at the same time. It is the
way to try the shell; `tools/dev-shell.sh` only shows how it looks.

```sh
tools/build.sh -d qemu-x86 packages image   # once, and after shell changes
tools/emu.sh start                          # window; add --headless for none
tools/emu.sh wait                           # until it is logged in (~20 s)
tools/emu.sh test                           # interaction tests (tests/emu)
tools/emu.sh stop
```

With the mouse: swipe up on the lock screen and type `123456`. Click or
swipe up on the home bar for home, hold it for recent apps, pull down from
the top left for notifications and the top right for quick controls.

Scripts use `tools/emu.sh tap X Y`, `swipe X1 Y1 X2 Y2`, `type TEXT`,
`shot FILE.png`, `sh 'CMD'` (root in the guest) and `user 'CMD'` (the session
user). `tools/emu.sh qml` runs the guest's shell on the repo's QML without
an image build, for trying a QML change in about 40 seconds.
`tools/emu.sh deploy wild-settings wild-shell` builds those packages and
installs them into the running guest; rebuild the image only when the base
system (image/, devices/) changes. Changes made
inside the guest last until `stop`; `reboot` keeps them.

The phone's system is read-only and updates as a whole, signed image into
the other of two slots, going back by itself if the new one does not start
properly ([docs/updates.md](docs/updates.md), releasing:
[docs/releasing.md](docs/releasing.md)). Emulator images give `/usr` a
writable development layer, so `deploy` and `qml` work as before; a
different version or slot starts from the image as built.
`tools/build.sh --version V image` builds release V, and
`tests/emu/system-update.py` runs an update and a rollback end to end.

## CI

The pipeline is plain scripts in [ci/](ci/), so it runs the same on any machine.

    ci/pipeline.sh            # lint and packages
    ci/pipeline.sh --image    # also build the QEMU image and boot-test it

## Layout

```
README.md     this file
docs/         architecture, threat model, updates, installer, porting
image/        debos recipes: rootfs and image
devices/      per-device config: qemu-virt, qemu-x86, oneplus-fajita, google-oriole
packages/     our Debian packages, each with debian/ packaging
apps/         Wild OS platform apps
tools/        build, run, flash and test scripts, and the build container
installer/    the web installer at wildos.io/install
kernel/       kernel builds and our patches, per chip
ci/           CI pipeline stages
```

## Licence

GPL-3.0, see [LICENSE](LICENSE). Packages built from other projects keep
their own licences, given in each package's `debian/copyright`.
