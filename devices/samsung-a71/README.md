# Samsung Galaxy A71 (a71)

Bring-up scaffold, planned for the port's Stage 1. Kernel: our
sm7150 kernel (`linux-image-7.1.0-sm7150-wildos`, kernel/sm7150).
Flashing: no fastboot on Samsung — Download mode (Heimdall) or a
root `dd` from the running Android system; see "Install and
rollback" below. Nothing in this directory has run on a phone yet;
every value below names its source, and the ones no source covers
are marked TODO for capture from the real unit in Stage 2.

Before the first flash, read docs/device-bringup.md: the Pixel 6
bring-up's lessons, with what to check on a Qualcomm bootloader —
and the porting spec's §D, which is this device's binding
constraint list (the reference unit is production infrastructure;
a flash is a scheduled outage and is confirmed in person first).

## The phone

Samsung Galaxy A71 (SM-A715F, 2020): Snapdragon 730G (SM7150-AB,
2× Kryo 470 Gold + 6× Silver), 6.7″ Super AMOLED Plus 1080×2400
panel, Adreno 618, WCN3990 Wi-Fi/Bluetooth, UFS 2.1. 6 or 8 GB RAM,
128 GB storage, 4500 mAh, dedicated microSD slot. Android 10 at
launch; the reference unit runs Android 13, bootloader already
unlocked and rooted (Magisk, Knox tripped) — no unlock wait.

## Partitions (no slots)

The A71 predates Samsung A/B on this line: one of everything, no
`_a`/`_b`. Measured on the real unit (2027-01-01, read-only:
`getprop`, `/dev/block/by-name`, `blockdev --getsize64`, `lpdump`):

| Wild OS | Partition | Size |
|---|---|---|
| boot image | `boot` | 64 MiB (67108864) |
| rescue (kept: it is the safety slot, see below) | `recovery` | 82,726,912 |
| must be blanked (stock DT overlay) | `dtbo` | 10 MiB (10485760) |
| system image (inside, replacing the dynamic partitions) | `super` | 8,053,063,680 |
| data (LUKS2, the root) | `userdata` | 117,732,929,536 |
| AVB (handling unverified, Stage 2) | `vbmeta` + `vbmeta_samsung` | 65,536 + … |

`super`'s logical partitions today: `system`, `vendor`, `product`,
`odm`, one copy each (metadata slot count 2 is dynamic-partition
metadata redundancy, not A/B). Before any flash, the small
partitions a factory image cannot restore must be backed up off
the phone: `persist`, `modemst1`, `modemst2`, `fsg`, `efs`,
`sec_efs`, `bksecapp`, `keystore`, `param` — across UFS LUNs
`sda`–`sdd`, not just `sda`.

## Porting notes

- **Slots and rollback are undecided, on purpose.** Wild OS's
  update design (docs/updates.md) wants a bad update to roll back
  by itself; a phone without slots needs its own answer before it
  can be offered to people. The decision waits until the phone
  boots, so DEVICE_SLOT_BACKEND in device.conf is empty and
  tools/build.sh refuses to build an image for a device that sets
  it empty. The recommended sequence (porting spec §D.1):
  microSD rootfs + recovery-as-safety-slot for bring-up, single-
  slot internal install after that, and the userdata-carved A/B
  (oriole pattern, needs U-Boot chainloaded on S-Boot — unproven
  here) as a later decision with the maintainer.
- **No fastboot, no web installer.** DEVICE_INSTALL is unset for
  the same reason the slot backend is empty: neither existing
  value is true for this phone, and wild-release refuses a device
  with no fastboot install rather than inventing one. The Samsung
  route (Heimdall scripts and/or the rooted-Android `dd` installer
  with its write-recovery-first, read-back-verify, watchdog
  guardrails) is spec §D.2; it needs a maintainer decision on
  whether it is in scope for the installer docs (spec §F).
- **The device tree is borrowed, honestly.** It is
  sm7150-mainline/linux PR #44's `sm7150-samsung-a715f.dts`
  (WiiPlayer2), carried as kernel/sm7150/patches-wildos/0001
  because the pinned tree does not have it yet. It covers
  regulators, charger + fuel gauge, UFS, microSD, USB-C, Bluetooth
  and the remoteprocs — and it has **no panel node and no
  touchscreen node**: the 1080×2400 simple-framebuffer in it is
  the bring-up display path, and display/touch bring-up is real
  work still to do, not a detail.
- **Charging looks structurally better than gemini's did.** The
  PM6150 charger (qcom_smbx, CHARGER_QCOM_SMB2) and QG fuel gauge
  are in the pinned tree and in pm6150.dtsi, the A71 tree enables
  both against its battery profile, and kernel/sm7150's fragment
  pins both built in — plus same-SoC evidence that PM6150 charging
  works on the POCO X2 (phoenix). None of it has run on an A71:
  whether it charges this phone, at what rate (plain 5 V only is
  the plan; the Type-C PD contract in the tree is a source-role
  advertisement, not a charging claim), and whether the gauge's
  percentage is honest are Stage 3 questions. Until answered:
  keep a working recovery on the phone and do bench work tethered.
- **Validation state (2027-01-02): compile-level only, against
  the pinned tree itself.** The flagged-checkout replacement was
  re-fetched from the official upstream
  (github.com/sm7150-mainline/linux, v7.2 branch at
  fd78d17954a8, tarball SHA-512 in kernel/sm7150/kernel.conf) and
  verified by its remote before cloning. Against it:
  - Config merge (defconfig + sm7150.config + wildos-base.config
    + wildos-sm7150.config → olddefconfig): every Wild OS fragment
    line applied, except the two known `=n` checker artefacts
    (CONFIG_KVM, CONFIG_NUMA_BALANCING — parents off, so kconfig
    leaves them unwritten; same artefacts as the gemini
    validation). Two real catches, both recorded in
    kernel/sm7150/README.md: upstream's ST_FTS_V521 symbol does
    not exist (STMFTS pinned instead) and ATH10K cannot be `y`
    (pinned `m`).
  - The A71 device tree compiled clean:
    `sm7150-samsung-a715f.dtb`, 89,446 bytes, no dtc warnings —
    PR #44's v6.14-era tree needed no adaptation against the
    v7.2 branch's DTSI files. The patch carrying it was also
    verified to apply cleanly to a pristine extract of the pin
    and reproduce the validated files byte for byte.
  - Targeted module builds compiled (with KBUILD_MODPOST_WARN=1,
    as in the gemini validation, because modpost otherwise refuses
    to link modules against a vmlinux that does not exist yet):
    `drivers/gpu/drm/msm` → msm.ko, `drivers/net/wireless/ath/
    ath10k` → ath10k_core.ko + ath10k_snoc.ko, `fs/erofs` →
    erofs.ko, `drivers/md` → dm-verity.ko, `drivers/input/
    touchscreen` → stmfts.ko; and the built-in charger/gauge
    directory build produced qcom_smbx.o and qcom_qg.o.
  - Not built: vmlinux/Image.gz (a full defconfig-class build is
    hours on the 4-core validation VM; the gemini validation made
    the same cut), any .deb (kernel/sm7150/build.sh packages after
    a full build; it has not run end to end), and of course
    nothing was flashed or booted anywhere.

## Install and rollback (summary; the spec is authoritative)

Porting spec §D in the workspace
(`A71-PORTING-SPEC.md`) is the full design. The shape: bring-up
boots a microSD rootfs with a known-good rescue image in
`recovery` (written first, read-back-verified, before `boot` is
touched) and a boot watchdog in the test image that falls back to
recovery; Download mode + Heimdall on a PC is the way back when
neither boots, which is in-person work. **No remote first flash
until the rescue-in-recovery path has itself been tested once in
person.** The reference unit runs house services, so every test
boot is also an outage window, agreed in advance.

## To test on the A71

In Stage order; none of it can be checked in the VM.

1. Stage 2 captures (read-only): stock `boot`/`dtbo` pulls for
   boot-image analysis (DEVICE_BOOTIMG_ARGS), `/sys/firmware/fdt`,
   the small-partition backups above, vbmeta handling.
2. Stage 3, in person: rescue-in-`recovery` proof and the
   Download-mode restore drill, timed, before any test kernel.
3. First test boot (microSD rootfs): kernel log, USB serial shell,
   per docs/device-bringup.md. Success is an initramfs shell.
4. Display/touch: simple-framebuffer first; then the panel node
   (panel identity from the downstream FDT) and the ST FTS
   touchscreen node on i2c7.
5. Charging: does the battery charge under Wild OS, at what rate,
   and does anything report its state? Compare against
   charge-in-recovery.
6. Wi-Fi association via ath10k/WCN3990 (SNOC); USB networking
   and SSH as the daily channel.
7. NBD for streamed updates: `modprobe nbd && ls /dev/nbd0`
   (kernel/wildos-base.config).
8. pstore round-trip across the stock and Wild OS kernels
   (ramoops at 0xa1300000 in the device tree).
