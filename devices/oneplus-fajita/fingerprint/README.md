# OnePlus 6T fingerprint

The in-display sensor is Goodix optical (this unit; some 6Ts have the
Silead GSL7000 instead). Capture, matching and template storage run in a
Qualcomm QSEE trusted app, `gfp9508` (Silead: `sl7000`), on the modem
partition. No open driver can read the sensor, so Wild OS runs OnePlus's
own stack, as it runs Google's on the Pixel 6 (`devices/google-oriole/fingerprint`).

## Pieces

| Piece | Where | State |
|---|---|---|
| `/dev/qseecom` and `/dev/ion` with the vendor ABI | `kernel/sdm845/patches/linux-7.3-sdm845/0001` (`wildos_qsee`) | works: OnePlus's `libQSEEComAPI.so` starts and shuts down `gfp9508` |
| `/dev/goodix_fp`: power, reset, interrupt, netlink 25 | `0002` (`goodix_oneplus_fp`) and the DT node in `0003` | works: the HAL opens it, touch-down and UI-ready reach it as netlink events |
| OnePlus's HAL module, `libQSEEComAPI`, `qseecomd` and their Android 11 runtime | `tools/extract-fingerprint-vendor -d fajita -V vendor_a.img -S <Android 11 GSI system.img>` | extracted (53 files), staged on the phone at `/var/lib/wildos-fp/android` |
| The trusted apps and `cmnlib`/`cmnlib64` | the phone's `modem_a/image`, under `/lib/firmware/updates/qcom/sdm845/oneplus6/qsee` and the chroot's `/vendor/firmware_mnt/image` | loaded by hand so far |
| OnePlus's HAL module in the chroot | `fp-chroot.sh` (devices, a fake `/sys` for the panel files, read-only persist, properties through the Pixel's shim) and `fp-hal-probe.c` | works: opens, enumerates (0 prints), authenticate captures an image in TrustZone; enroll is refused without a gatekeeper token (`GF_ERROR_UNTRUSTED_ENROLL`) |
| Panel high brightness at the sensor | kernel patch `0004`: `hbm` on the panel's DSI device, OnePlus's DSI_CMD_SET_HBM_ON_5 | built, needs an image to try |
| The bridge to fprintd | `packages/wildos-fingerprint/bionic/bridge/fajita-fp-bridge.c`, the Pixel bridge's protocol | runs in the chroot: READY, STATUS, LIST answered; `fp-ctl.py` talks to it by hand |

## How we know the app runs

`qsee-test.c` (static, glibc) drives our ioctls the way `libQSEEComAPI`
does: ION alloc and map, the image in, `LOAD_APP`, `SET_MEM_PARAM`, a query
from a second client (answers "already loaded" with the same app id, as
the vendor driver does), `UNLOAD_APP`. `qsee-vendor-test.c` (NDK, API 30)
calls the vendor library itself inside the chroot:

```
QSEECom_start_app(/vendor/firmware_mnt/image, gfp9508): 0
QSEECom_shutdown_app: 0
```

## What a capture looks like now

`fp-hal-probe ... auth` with a touch-down and UI-ready written to
`/sys/devices/platform/fingerprint/{touch,ui_ready}`: Auth Down, acquired
1000 (finger down), the dim layer asked for, the sensor woken, finger
ready, a capture, then `GF_ERROR_PREPROCESS_FAILED`: right for an empty
sensor under normal brightness.

## Not to do without the owner's go

TrustZone keeps the apps' secure storage in the RPMB and in `persist`
(`persist/data`, with the factory calibration in `persist/engineermode`).
Nothing here writes either yet: listener requests are refused by the
driver, `qseecomd` has not run, and the driver refuses key management and
service commands (RPMB provisioning among them) outright.

## Packaged

The stack above runs as a service on a 6T image: `wildos-fingerprint`
(`wildos-fp-fajita`, `packages/wildos-fingerprint/README.md`, "The OnePlus
6T") with `wildos-android11-runtime` for Android 11's runtime. On first
start `wildos-fp-fajita-setup.service` builds `/var/lib/wildos-fp/android`
from the phone's own vendor and modem partitions (what `stage-fp.sh` and
`tools/extract-fingerprint-vendor -d fajita` did by hand), and
`wildos-fp-fajita.service` does what `FP_QSEECOMD=1 fp-chroot.sh` does,
in the Pixel's sandbox. A phone with the bring-up tree from `stage-fp.sh`
has no `MANIFEST`: move `/var/lib/wildos-fp/android` aside (and its
`data/vendor/wildos-fp-gk` to `/var/lib/wildos-fp/data/vendor/` to keep the
gatekeeper secret) and start the setup unit.
