# msm8996 kernel family

For the Xiaomi Mi 5 (gemini); see `devices/xiaomi-gemini/`.

Mobian publishes no msm8996 kernel, so neither of the usual routes in
kernel/README.md works. This family follows the gs101 pattern instead:
`kernel.conf` pins the msm8996-mainline tree and postmarketOS's config
for the SoC by SHA-512 (the hashes are postmarketOS's own, from
`linux-postmarketos-qcom-msm8996`'s APKBUILD), and `build.sh` layers
`kernel/wildos-base.config` and `wildos-msm8996.config` on top and
packages the result as `linux-image-…-msm8996-wildos`, plus
`firmware-wildos-msm8996` from the pinned firmware-xiaomi-gemini
tarball and firmware.list.

The tree matters beyond the config: it carries the msm8996 patch stack
that mainline does not have, including the SMBCHG charger driver
(`drivers/power/supply/qcom-smbchg.c`) that the family fragment pins
(`CONFIG_CHARGER_QCOM_SMBCHG=y`). A build against plain mainline —
which is what the port's first validation used — drops that symbol and
cannot charge the phone.

`patches-wildos/` holds two source patches:

- `0001-arm64-dts-qcom-xiaomi-msm8996-include-pmi8996.patch` adds the
  `#include "pmi8996.dtsi"` that `msm8996-xiaomi-common.dtsi` is
  missing. The Xiaomi common file only included pmi8994.dtsi, so the
  SMBCHG charger and the fuel gauge bound with their PMI8994 driver
  data: the charger's termination-current and input-limit tables have
  different register encodings on PMI8996, and the gauge used the rev1
  SRAM register map where PMI8996 has the rev3 map, so every
  fuel-gauge SRAM read would have gone to the wrong registers. The
  OnePlus and Sony msm8996 common files already include pmi8996.dtsi;
  the Xiaomi file never got it.
- `0002-power-supply-qcom-smbchg-fix-aicl-warning.patch` fixes a
  warning in the SMBCHG driver's AICL-done handler: it printed
  `ERR_PTR(ret)`, but `ret` is never assigned in that handler — the
  failure value is `ilim`, from `smbchg_usb_get_ilim()`. Cosmetic;
  the handler's behaviour is unchanged.

Everything else gemini has needed so far is config or device tree,
not a source change.
