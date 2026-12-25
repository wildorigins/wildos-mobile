# Google Pixel 3 (blueline)

Bring-up. Not tried on a phone yet: everything here is built from the 6T
port, the Pixel 3's published board configuration and its mainline device
tree, and the "To test" list at the end is what has to be checked first.

The Pixel 3 has the same Snapdragon 845 as the OnePlus 6T, so it runs the
same kernel (kernel/sdm845), the same firmware package and the same Mobian
Qualcomm services. What differs is the device tree, the panel and touch
controller, the partition sizes and Google's firmware layout.

The Pixel 3 XL (crosshatch) is a different phone (other panel, other device
tree) and is refused by the installers (fastboot product `crosshatch`).

## Before installing

- **Unlock the bootloader**: Developer options, OEM unlocking, then
  `fastboot flashing unlock`. Verizon Pixel 3s cannot be unlocked.
- **Put Google's last Pixel 3 factory image (Android 12) on both slots.**
  Wild OS writes its own boot and system to slot A and slot B and leaves
  the bootloader, radio and vendor firmware as they are. If slot B's
  bootloader or radio is older than A's, a later slot switch (every update)
  can fail. Flash the factory image with Google's `flash-all.sh`, then
  `fastboot --set-active=other`, `fastboot reboot-bootloader` and run
  `flash-all.sh` again, or flash `bootloader` and `radio` with
  `--slot=all`. Check: `fastboot getvar version-bootloader` and
  `fastboot getvar version-baseband` give the same answer on both slots.
- The 6T has an install helper that copies the running slot's firmware to
  the other one; the Pixel 3 doesn't need it once the factory image is on
  both slots, so `DEVICE_HELPER_IMAGE` is not set.

## Partitions and slots

From LineageOS `android_device_google_crosshatch`, `BoardConfig-common.mk`
(lineage-22.2), which builds both the Pixel 3 and 3 XL:

| Wild OS | Partition | Size |
|---|---|---|
| boot image, slot A / B | `boot_a`, `boot_b` | 64 MiB (`BOARD_BOOTIMAGE_PARTITION_SIZE := 0x04000000`) |
| system image, slot A / B | `system_a`, `system_b` | 2952790016 bytes, 2816 MiB |
| data (LUKS2, the root) | `userdata` | the rest: about 50 GiB on a 64 GB phone |
| not used | `vendor_a/b`, `product_a/b`, `dtbo_a/b` (8 MiB, erased for mainline), `vbmeta_a/b` | |

Stock Android boots a header v2 image with the dtb inside it. postmarketOS
(pmaports `device-google-blueline`) boots a header v0 image with the dtb
appended to the kernel, base 0x0, kernel 0x8000, ramdisk 0x01000000, tags
0x100, page 4096, and that is what `DEVICE_BOOTIMG_ARGS` copies. Confirm
with `fastboot getvar partition-size:boot_a` (expect `0x4000000`) and
`fastboot getvar partition-size:system_a` (expect `0xb0000000`).

Slots: `DEVICE_SLOT_BACKEND=qcom`, the same GPT attribute bits and type
GUID swap as the 6T (the Pixel 3 uses Qualcomm's `bootctrl.sdm845`). Run
`qcom-gpt check` and `qbootctl` on the phone before trusting an update.

## Kernel

`qcom/sdm845-google-blueline.dtb`, from our sdm845 kernel. Two versions of
that tree exist:

- **Mainline** has the display (LG SW43408 OLED), GPU, Wi-Fi, Bluetooth,
  modem, NFC, USB, UFS and charging, but **no touchscreen**: only a comment
  where the ST FTS5 sits on i2c2, and no speakers or cameras.
- **sdm845-mainline** (gitlab.com/sdm845-mainline/linux, branch
  sdm845/7.1-dev), which Mobian's sdm845 kernel follows, adds the
  touchscreen (`st,stmfts5`, driver `stmfts`), both CS35L36 speaker amps,
  the cameras and the flash LED. Its `sdm845.config` already builds
  `DRM_PANEL_LG_SW43408=y`, `TOUCHSCREEN_STMFTS=m` and `SND_SOC_CS35L36=m`.

`export-boot.sh` stops the build if the dtb it would ship has no
`st,stmfts5` node: without touch nobody can type the PIN. If that happens,
the kernel pin (`kernel/sdm845/kernel.conf`) needs a Mobian upload that
carries the Pixel 3's touchscreen, or a patch in
`kernel/sdm845/patches/` that adds the node from sdm845-mainline.

The touch controller loads `ftm5_fw.ftb`, which droid-juicer copies from
the vendor partition.

## Firmware

Everything signed for the phone comes from its own partitions on first
start (droid-juicer, `google,blueline.toml`) into
`/var/lib/wildos/firmware/qcom/sdm845/pixel3` as split `.mdt` images.
The device tree asks for `qcom/sdm845/Google/blueline/<name>.mbn`, so
`blueline-firmware-links` links every file across and gives each `.mdt` a
`.mbn` name (the kernel's mdt loader finds the `.bNN` segments beside
whatever name it opened). It also links the Bluetooth NVM to
`qca/crnv21.bin`. Wi-Fi's board data is `Google_blueline` in
linux-firmware's `ath10k/WCN3990/hw1.0/board-2.bin`.

## What to expect

| Part | State |
|---|---|
| Display, GPU, touch | Expected to work (with the touch node, above) |
| Wi-Fi, Bluetooth, USB, charging | Expected to work |
| Mobile data, calls | Modem starts on postmarketOS; untested here |
| Speakers, microphones | Amps in sdm845-mainline's tree; no UCM profile yet |
| Cameras | In sdm845-mainline's tree; not wired into wild-camera |
| Rotation, proximity | Not yet: the sensor DSP's files are not copied |
| Fingerprint, NFC | Not yet (see device.yaml) |
| Vibration | Not yet: the Pixel 3's haptics chip is not in the device tree |

## To test on a Pixel 3

1. `fastboot boot boot.img` from a release, before flashing: does ABL
   start a header v0 image without an AVB footer (it does for
   postmarketOS)? Does the screen and touch work at the PIN screen?
2. `cat /proc/cmdline`: `androidboot.slot_suffix=` is present.
3. `ls -l /lib/firmware/updates/qcom/sdm845/Google/blueline/` after the
   first start, and `dmesg | grep -i -e remoteproc -e zap -e ath10k`.
4. `sudo /usr/lib/wildos/update/slot info`, `qbootctl` and
   `qcom-gpt check` agree.
5. `ls /dev/bsg/ufs-bsg0` (qbootctl's boot LUN switch needs it).
6. An update end to end and a rollback, as in
   devices/oneplus-fajita/README.md, "To test on the 6T", items 5 and 6.
