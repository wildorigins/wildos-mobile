# Google Pixel 3 XL (crosshatch)

Bring-up. Wild OS starts on a real Pixel 3 XL, takes the PIN by touch,
unlocks and connects to Wi-Fi (first on 2026-12-20). It is not ready for
daily use: it feels slow, the cameras have no autofocus, and calls, texts
and mobile data have never been tried. There is no release for it; build it
with `tools/build.sh -d google-crosshatch image`.

The Pixel 3 XL has the same Snapdragon 845 as the OnePlus 6T, so it runs the
same kernel (`kernel/sdm845`), firmware package and Mobian Qualcomm services.
The device tree, screen, touch controller, partition sizes and Google's
firmware layout differ. The smaller Pixel 3 (blueline) has another screen and
touch controller and needs its own port.

## What works and what does not

These results are from one phone, between 2026-12-19 and 2026-12-21, on
kernel 7.3.9. The kernel is now 7.3.11, which **no phone has run yet**, so
what works has to be checked again.

| Part | State |
|---|---|
| Start, PIN screen, unlock | Works |
| Display | Works: picture, brightness slider, screen off and on |
| Touch | Works, about 120 reports a second |
| GPU | Works: Adreno 630 through msm |
| Wi-Fi | Works |
| USB | Works: the development image's serial console and journal |
| Sound | Works: video sound plays. Microphones not tried |
| Bluetooth | Finds devices; pairing and audio not tried. `bootmac-bluetooth.service` fails to set the address |
| Smoothness | **Slow.** The whole phone feels slow in use, cause not found (see "Open problems") |
| Cameras | **Partly.** Front (IMX355) and rear (IMX363) show and capture. No autofocus, because nothing drives the focus motors, so pictures are soft. Saved rear photos have a green cast |
| Browser | **Pages stay blank** with Hardened memory on, which is the default. They load with it off (see "Open problems") |
| Calls, texts | **Not tested**: no SIM was in the phone. The modem firmware loads and ModemManager sets the modem up |
| Mobile data | **Not tested**: no SIM. IPA sets up without an error |
| Suspend, battery life, charging | Not tested |
| System updates, rollback, slot switch | Not tested |
| Android apps | Not tested |
| Rotation, proximity | Not set up: the sensor DSP's configuration is not copied |
| Fingerprint, NFC | Not set up: the fingerprint sensor runs through Google's Trusty, and neard is untested on the PN557 |
| Vibration | Not set up |

## Before installing

Installing wipes the phone, and it is not a `flash-all.sh` install: this
bootloader does not accept every step (next section).

- **Unlock the bootloader**: Developer options, OEM unlocking, then
  `fastboot flashing unlock`.
- **Start from Google's last factory image (Android 12) on both slots.**
  Wild OS leaves the bootloader, radio and vendor firmware as they are, and
  an older bootloader or radio on one slot can make a slot switch fail. The
  image is `crosshatch-sp1a.210812.016.c2-factory-27f59137.zip`, SHA-256
  `27f59137f9802f6913f92d820bb0cbd80793f6e4a80c5f05e1242810903d4aea`.
- **Keep that image** as the way back to Android.

## How it was installed

On a phone coming from LineageOS 22.2, bootloader b1c1-0.4-7617406:

- **The bootloader refuses `fastboot flash system_a`** ("should be flashed
  in fastbootd") and `fastboot boot`, so the generated `flash-all.sh` stops
  at the system image. Flash `boot_a` and `boot_b` with fastboot, then write
  `system_a` and `system_b` with `dd` from a root shell on the phone. A
  development image has that shell on its first USB serial port while the
  phone waits at the PIN screen; a custom recovery with `adb` works too.
- **Vendor firmware.** Android 10 and later keep `vendor` inside a super
  partition whose metadata sits at the start of `system_a`, which Wild OS
  overwrites. Write `vendor.img` from the factory image, unsparsed, to the
  physical `vendor_a` partition the same way. droid-juicer copies the Wi-Fi,
  modem, DSP, GPU and Bluetooth firmware from it on the first start and
  restarts the phone once.
- **If the first start dies between choosing the PIN and the system coming
  up**, the lock screen never learns the PIN. Zero the start of `userdata`
  and start again.

## Partitions and slots

Sizes are from LineageOS `android_device_google_crosshatch`,
`BoardConfig-common.mk` (lineage-22.2):

| Wild OS | Partition | Size |
|---|---|---|
| boot image, slot A / B | `boot_a`, `boot_b` | 64 MiB |
| system image, slot A / B | `system_a`, `system_b` | 2952790016 bytes, 2816 MiB |
| data (LUKS2, the root) | `userdata` | the rest |

The boot image is header v0 with the device tree appended to the gzip kernel,
as postmarketOS builds it. `DEVICE_SLOT_BACKEND=qcom` is the 6T's slot code;
nothing here has switched slots with it on this phone yet.

## Kernel

Mobian's 7.3.11 with our patches. The phone was brought up on 7.3.9, which
Mobian has since replaced. The OnePlus 6T builds from the same source, so
7.3.11 has to be tested on a 6T before this port is merged.

The device tree is `qcom/sdm845-google-crosshatch.dtb`. Mobian's lacks three
parts, added by our patches in `kernel/sdm845/patches`:

- **0008, touchscreen**: a Samsung S6SY761 at 0x48 on i2c2, from Google's
  `sdm845-c1-touch.dtsi`. Its reset (GPIO 99) and the switch between the
  processor and the sensor hub (GPIO 136) are held high by GPIO hogs, since
  the driver drives neither. `export-boot.sh` stops the build if the device
  tree lacks the node or the kernel package lacks the `s6sy761` module.
- **0009, screen**: the S6E3HA8 panel driver learns the Pixel 3 XL's start-up
  commands and brightness, from Google's
  `dsi-panel-s6e3ha8-dsc-wqhd-cmd.dtsi`. The bootloader's framebuffer is
  disabled, because the unlock screen would open it and go black when msm
  takes over. `dispcc_sdm845` has to be in the initramfs or msm never starts.
- **0010, rear camera**: the IMX363, on both the Pixel 3 and 3 XL.

Patch 0011 changes msm for every sdm845 phone (see "Open problems").

The bootloader ends the command line with `console=null`, so the kernel needs
`CONFIG_NULL_TTY=y`. Without it udev dies in the initramfs and the phone
restarts over and over.

If the phone resets shortly after ModemManager sets up the modem, add
`modprobe.blacklist=ipa` to the command line. It did that before patch 0009
and has not since; why is not known.

## Firmware

Everything signed for the phone comes from its own partitions. droid-juicer
has no configuration for crosshatch, so the overlay ships
`google,crosshatch.toml`: its Pixel 3 file without the touch firmware, which
the XL's touch controller keeps in its own flash. The files land in
`qcom/sdm845/pixel3` as split `.mdt` images, and `crosshatch-firmware-links`
gives them the `.mbn` names the device tree asks for.

## Open problems

- **Slowness.** Lost frames were one part: the kernel refused about 80
  finished frames in two and a half minutes ("Atomic commit failed: Device or
  resource busy"). With patch 0011 none of about 7000 were refused, but the
  phone felt no faster. Measured and ruled out: the GPU's lowest speed (257
  or 520 MHz gives the same share of late frames), the animation scale, and
  touch (17 to 60 ms from first touch to a new picture in most samples).
- **Browser frames.** About 11% of its frames are late against 4% elsewhere,
  and pages show artifacts while scrolling. Suspected, not proven:
  `apps/browser/qml/BrowserPage.qml` animates the page's margins with its
  bars, so the page is laid out again on every frame.
- **Blank browser pages.** Chromium's sandbox refuses `MADV_DONTNEED_LOCKED`,
  which hardened_malloc treats as fatal, so every renderer dies. Not specific
  to this phone. A fix was tried here and pages loaded, but it is not part of
  this port.
- **Memory.** With a few apps open, 300 to 500 MB of the 4 GB is left, and
  wildos-perfd closes background apps.
- **Green rear photos.** White balance starts again when the camera changes to
  full size for a photo, and the burst is taken before it settles (gains R
  1.34 B 1.17, where the preview had settled at about R 1.7 B 1.45).

The `a6xx_gmu_init` "Mx Level 416 not found" errors at start are harmless.

## To test next

1. On 7.3.11, everything the table lists as working, starting with the
   picture and touch at the PIN screen, the unlock and Wi-Fi.
2. With a SIM: calls both ways, texts both ways, mobile data.
3. Suspend and wake, and battery use overnight.
4. `sudo /usr/lib/wildos/update/slot info`, `qbootctl` and `qcom-gpt check`
   agree, and `/dev/bsg/ufs-bsg0` exists. Only then an update from start to
   finish and a rollback.
5. Charging, Bluetooth pairing and audio, microphones.
