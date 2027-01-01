# sm7150 kernel family

For the Samsung Galaxy A71 (a71); see `devices/samsung-a71/`.

Mobian publishes no sm7150 kernel, so neither of the usual routes in
kernel/README.md works. This family follows the gs101 pattern
instead: `kernel.conf` pins the sm7150-mainline tree
(github.com/sm7150-mainline/linux, branch v7.2 at
`fd78d17954a86ea6ceb0c535e618ea129e09f8dd` — its Makefile reports
7.1.0, hence the package version) by SHA-512, and `build.sh` layers
`kernel/wildos-base.config` and `wildos-sm7150.config` on top of the
tree's own defconfig + `arch/arm64/configs/sm7150.config` and
packages the result as `linux-image-…-sm7150-wildos`, plus
`firmware-wildos-sm7150` from firmware.list. The same tree is what
postmarketOS's `linux-postmarketos-qcom-sm7150` packages.

`patches-wildos/` holds one source patch:

- `0001-arm64-dts-qcom-add-samsung-galaxy-a71.patch` adds the
  Galaxy A71 device tree (`sm7150-samsung-a715f.dts`) and its
  Makefile line. The tree is sm7150-mainline/linux PR #44's,
  unmerged upstream as of the pin; carrying it here is what makes
  this a device port instead of a generic SoC build. Everything
  else the A71 has needed so far is config, not a source change.

Two things the validation build (2027-01-02, against the pinned
tree itself) found in the upstream config, recorded here so they
are not rediscovered the hard way:

- `sm7150.config`'s `CONFIG_TOUCHSCREEN_ST_FTS_V521=y` names no
  symbol in this tree — olddefconfig drops it silently. The in-tree
  ST FTS driver is STMFTS; `wildos-sm7150.config` pins that instead.
  (build.sh therefore checks only the Wild OS fragments, never the
  tree's own fragment: Wild OS overrides parts of it on purpose,
  and it carries dead lines like this one.)
- `sm7150.config`'s `CONFIG_ATH10K=y` cannot take: defconfig's
  CFG80211/MAC80211 are modules, so olddefconfig demotes ATH10K
  to `m`. The family fragment pins `m` honestly.
