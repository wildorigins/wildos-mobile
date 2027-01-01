# Google Pixel 6 (oriole)

Second bring-up rig, after the OnePlus 6T. Tensor GS101, 8 GB LPDDR5, 128 GB
UFS (SK Hynix). Not a Wild OS target yet: it exists to pilot porting a phone
that has little mainline support, using Google's published kernel source and
captures from the running Android.

The development phone, wiped on 2026-11-23 after its storage was backed up. Bootloader unlocked, stock Android 17 `CP3A.261005.002.A1` (October
2026), rooted with Magisk v31.1 by patching `boot` (the Pixel 6 has no
`init_boot`). Kernel: GKI `6.1.162-android14-11` plus 316 vendor modules.

## Inventory

`inventory/` is the output of `tools/capture/inventory.sh` on 2026-11-23:
device tree, bound drivers per bus, loaded modules with modinfo, interrupts,
memory map, regulators, clock counts, thermal zones, firmware hashes, init
scripts, SELinux policy and the HAL list. The serial number and SoC id are
replaced with `SERIAL` and `SOCID`. Firmware files are listed by hash only.

## What the hardware is

| Part | Chip | Bus | Mainline today |
|---|---|---|---|
| SoC | Google Tensor GS101 (Exynos-derived) | | CPUs, pinctrl, some clocks, watchdog, UFS |
| Modem | Samsung Exynos 5123 (`s51xx`) | PCIe 0, booted over SPI (`cpboot_spi`) | none; Samsung CPIF and DIT drivers in Google's tree |
| Wi-Fi, Bluetooth | Broadcom (`bcmdhd`) | PCIe 1 | `brcmfmac` may cover it, unchecked |
| GPS | Broadcom BCM4775 | SPI | none |
| Touch | ST FTS | SPI | `st-fts` style drivers exist, unchecked |
| Speaker amps | Cirrus CS35L41 x2 | SPI | yes (`cs35l41`) |
| Haptics | Cirrus CS40L25A | I2C | partial upstream |
| Audio routing | Google AoC (always-on co-processor) | own bus, 69 devices | none; closed firmware |
| Display | Samsung DPU (DECON, DSIM) | | simple framebuffer only |
| PMICs | Samsung S2MPG10 and S2MPG11 | I2C (via ACPM) | S2MPG10 being upstreamed |
| USB-C, charger, fuel gauge | Maxim MAX77759 | I2C | TCPC driver missing upstream |
| Wireless charging | IDT P9412 | I2C | none |
| NFC, secure element | ST21NFC, ST54, ST33 | I2C, SPI | NFC partial |
| Laser autofocus | ST VL53L1 | I2C | yes (`vl53l1x`) |

## Kernel route

Wild OS runs on the gs101 mainline kernel (kernel/gs101): M8's
gs101-mainline tree with pixel6-mainline-nura's patches and config, plus
kernel/gs101/wildos.config. Google's own GKI kernel cannot run Wild OS: it
is built without devtmpfs and fhandle, which systemd needs. It is still
useful for bring-up captures (bringup/ boots it from RAM with our init).

## Safety

- `flash-slot.ps1` writes only `boot_X` and `vendor_boot_X` of one slot,
  after checking the phone is an unlocked oriole. Bring-up uses slot b;
  slot a keeps Android.
- `restore-stock.ps1` puts a factory image back and refuses one whose
  bootloader is older than the phone's (anti-rollback).
- Both slots hold the same bootloader (slider-17.0-15681480, checked from
  the partition backup on 2026-11-23), so an A/B switch cannot land on an
  older one.
- Every partition a factory image cannot restore (efs, efs_backup, persist,
  modem_userdata, devinfo, mfg_data, the bootloader LUNs) is backed up,
  hash-checked, on the NAS (`Pixel 6 partitions (2026-11-23)`), made with
  `tools/capture/backup-partitions.sh`.
- The A/B slot state lives in `devinfo` (lib/slot's `devinfo` backend, in
  wildos-mobile-update); a slot switch also switches the UFS boot LUN.

## Bring-up tools (bringup/)

- `make-ramboot.sh`: Google's kernel plus `init` as a `fastboot boot` image.
- `make-mainline.sh`: boot.img and vendor_boot.img for the gs101 kernel.
- `ramboot.ps1`, `serial.ps1`, `push.ps1`, `logcap.ps1`: boot from RAM,
  run commands and copy files over the init's USB serial shell (first
  interface), and save the live kernel log (second interface) on the PC.
- `drmfill.c`: lights the panel through KMS, no libdrm.

## Boot chain and install

Stock bootloader (ABL) → our U-Boot in boot_a / boot_b (u-boot/, one build
per slot; silent, it draws only the Wild OS logo and starts Wild OS, and its
menu, where entry 2 shows every message, comes up only if that fails) →
the gs101 kernel, initramfs, device tree and cmdline.env from wboot_a /
wboot_b, which sit in a GPT of 4096-byte sectors inside userdata, next to
system_a / system_b and wild-data. U-Boot is needed because the stock
bootloader hands a mainline kernel a device tree without the firmware's
memory carve-outs; U-Boot copies them across. Goal: bake those into our
device tree and boot straight from ABL, dropping U-Boot.

`install.ps1` installs a build (`tools/build.sh -d google-oriole image`);
vbmeta goes on both slots with verification off, or ABL refuses U-Boot.
`restore-stock.ps1` puts Android back.

Open: switching slots from Linux. ABL takes the slot from the UFS boot
LUN as well as from devinfo (a devinfo-only change was ignored on
2026-11-23), and on a mainline kernel there is no boot_lun_enabled sysfs
file: lib/slot's devinfo backend needs to set bBootLunEn through the UFS
BSG node before RAUC can switch slots on this phone. Until then, switch
with `fastboot --set-active`.

## Firmware

Google's firmware (AoC, Wi-Fi and Bluetooth, speaker amps, haptics, the
sensor registry) is never in a Wild OS image. At a phone's first start,
before udev loads any driver, `oriole-firmware` reads the liblp tables of
the phone's own `super` partition (one per slot, and after an Android update
only the newer slot's is right), maps the newest complete vendor partition
read-only and copies the files into `/var/lib/wildos/firmware`, which the
initramfs binds over `/usr/lib/firmware/updates`. Installing Wild OS
leaves `super` as Android had it, so the files are always the phone's own.

## Gotchas

- Never read `/sys/kernel/debug/clk/clk_summary`. It recalculates clock rates
  by reading registers inside power-gated blocks and panics the kernel
  (asynchronous SError, seen twice on 2026-11-23). Read the per-clock
  `clk_enable_count` instead.
- Audio does not go through a normal ALSA codec path: every PCM is an AoC
  endpoint (`aoc-snd-card`). The speaker amps stay off until
  oriole-speaker-setup has loaded their protection firmware and this phone's
  factory calibration from persist; udev starts it when the card appears.
  Never let alsa-restore run (it wedges the AoC), and keep mmap off on the
  speaker endpoint (it plays loud noise). UCM gives PipeWire a Speaker sink
  (EP6, hw:0,5) and a Mic source (EP1, hw:0,8). All of it is from
  pixel6-mainline-nura.
- On Google's kernel without Android: there is no devtmpfs (make /dev from
  sysfs), insmod does not apply `module.param=` from the command line
  (ufs_pixel_fips140 panics without its LBAs), loading one module at a time
  needs `deferred_probe_timeout=120` or exynos_mct panics, the two hardware
  watchdogs must be fed, and the display driver drops the blue channel of
  XRGB8888 framebuffers.
- A hung bring-up boot needs a forced reset: unplug USB first (charging
  keeps it from resetting), then hold power + volume down, or power +
  volume up, for well over 30 seconds.
- With the screen locked, Magisk cannot show its prompt and denies root over
  adb, then remembers it. Keep the screen on while plugged in
  (`settings put global stay_on_while_plugged_in 7`).
