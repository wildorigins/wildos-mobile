# Bring-up tooling for gemini

Nothing here yet. Fajita's `bringup/` is the model: a minimal RAM-booted
init (`init`, `make-ramboot.sh`), a boot-image packer (`mkboot.py`), a
framebuffer DT overlay and I2C/touch/key probe scripts. The scripts are
Qualcomm-generic in shape but carry fajita's panel, addresses and product
strings; port them one at a time as Stage 1 needs them, in this order:

1. `mkboot.py` + `make-ramboot.sh` + `init` — RAM boots via
   `fastboot boot`, nothing flashed. Gemini's mkbootimg values are in
   `../device.conf` (base 0x80000000, page size 4096, header v0).
2. The USB console overlay in `../overlays/` already gives a root shell
   and the kernel log over USB from the initramfs (`wildos.dev=1`).
3. `fb.dtso` — only if simple-framebuffer does not come up from the
   mainline DTS alone; msm8996's bootloader framebuffer handover differs
   from sdm845's, so expect to write a gemini overlay rather than copy
   fajita's.

Read docs/device-bringup.md before the first boot attempt: back up every
partition a factory image cannot restore, and have the stock fastboot ROM
ready as the way back.
