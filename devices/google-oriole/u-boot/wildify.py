#!/usr/bin/env python3
"""Adapts M8's U-Boot for the Pixel 6 (u-boot-gs101, oriole branch) to boot
Wild OS. Run from the top of the U-Boot tree; it edits two files in place.

- A "Wild OS" boot entry, run at once (the menu shows only if it fails). It
  loads vmlinuz, initramfs, gs101-oriole.dtb and cmdline.env from partition
  WILD_SLOT_PART of the GPT inside userdata (1 = wboot_a, 2 = wboot_b): each
  slot's boot partition (boot_a, boot_b) carries a U-Boot built for it, so
  the stock bootloader's slot choice picks the kernel too.
  The stock bootloader passes no slot to a kernel it did not load, so
  U-Boot names its own (androidboot.slot_suffix) for the initramfs and
  boot-health.
- wild_bootargs (from cmdline.env) is appended to the stock bootloader's
  command line that U-Boot hands on: the slot suffix and serial number stay,
  and the OS adds its root and the system image's verity hash.
- The stock bootloader's reserved-memory nodes are copied without their
  phandles: they are numbered in the stock tree, and one clashed with a
  phandle of ours (tpu_fw took the haptics I2C bus's pin settings, so that
  bus waited for a memory region forever and never probed).
- A normal start shows only the Wild OS logo (logo.py), where Plymouth
  draws the same picture next: no text, no menu, no wait. The console is
  silent until the Wild OS entry fails; then the menu comes up as before.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import logo  # noqa: E402

def edit(path, old, new, count=1):
    s = open(path).read()
    if old not in s:
        sys.exit(f"{path}: expected text not found: {old[:60]!r}")
    open(path, "w").write(s.replace(old, new, count))

C = "board/google/oriole/oriole.c"
H = "include/configs/oriole.h"

# Debian's clang 19 cannot prove FIELD_PREP's masks constant here and leaves
# an undefined __compiletime_assert for the linker. The same three fields as
# plain shifts (core.h: FLADJ bits 21:8, 240MHZDECR 30:24, PLS1 bit 31).
edit("drivers/usb/dwc3/core.c", '''	reg |= FIELD_PREP(DWC3_GFLADJ_REFCLK_FLADJ_MASK, fladj)
	    |  FIELD_PREP(DWC3_GFLADJ_240MHZDECR, decr >> 1)
	    |  FIELD_PREP(DWC3_GFLADJ_240MHZDECR_PLS1, decr & 1);''', '''	reg |= (((u32)fladj << 8) & DWC3_GFLADJ_REFCLK_FLADJ_MASK)
	    |  (((u32)(decr >> 1) << 24) & DWC3_GFLADJ_240MHZDECR)
	    |  (((u32)(decr & 1) << 31) & DWC3_GFLADJ_240MHZDECR_PLS1);''')

edit(C, "int ft_board_setup(void *blob, struct bd_info *bd)\n", '''/*
 * Wild OS: keep the stock bootloader's command line (slot, serial number,
 * boot reason) and append the OS's own from wild_bootargs.
 */
static void oriole_append_bootargs(void *blob, int chosen)
{
	const char *extra = env_get("wild_bootargs");
	const char *abl;
	char *all, *p;
	int len;

	if (!extra || !*extra)
		return;
	abl = fdt_getprop(blob, chosen, "bootargs", &len);
	if (!abl)
		abl = "";
	all = malloc(strlen(abl) + strlen(extra) + 2);
	if (!all)
		return;
	strcpy(all, abl);
	/*
	 * Android maps the Wi-Fi chip's DMA through the IOMMU and so turns the
	 * kernel's bounce buffer off. Wild OS has no IOMMU mapping for it: the
	 * chip reaches only the first 4 GiB, and without bounce buffers a
	 * buffer above that wedges bcmdhd while it holds the network lock.
	 */
	p = strstr(all, "swiotlb=noforce");
	if (p)
		memset(p, ' ', strlen("swiotlb=noforce"));
	if (*abl)
		strcat(all, " ");
	strcat(all, extra);
	if (fdt_setprop_string(blob, chosen, "bootargs", all))
		printf("oriole: setting bootargs failed\\n");
	free(all);
}

int ft_board_setup(void *blob, struct bd_info *bd)
''')

edit(C, '''		printf("oriole: copying bootloader /chosen failed: %s\\n",
		       fdt_strerror(ret));
	return 0;''', '''		printf("oriole: copying bootloader /chosen failed: %s\\n",
		       fdt_strerror(ret));
	oriole_append_bootargs(blob, doff);
	return 0;''')

edit(H, "#define CFG_SYS_SDRAM_BASE\t0x80000000\n", '''#define CFG_SYS_SDRAM_BASE\t0x80000000

#include <linux/stringify.h>

/* Wild OS: the partition of userdata's GPT this copy boots (1 a, 2 b). */
#ifndef WILD_SLOT_PART
#define WILD_SLOT_PART 1
#endif
''')

menu = H and open(H).read()
start = menu.index('\t"bootmenu_0=')
end = menu.index('\t"bootcmd=')
entries = [l for l in menu[start:end].splitlines() if l.strip()]
# Second: the same boot with every kernel and systemd message on screen and
# no reboot on a panic, for finding out why a start fails.
entries.insert(0, '\t"bootmenu_0=Wild OS, showing every message=run boot_wild_verbose\\0" \\')
renumbered = []
for i, line in enumerate(entries, start=1):
    head, rest = line.split("=", 1)
    renumbered.append(f'\t"bootmenu_{i}={rest}')
wild = '''	"silent=1\\0" \\
	"wild_part=" __stringify(WILD_SLOT_PART) "\\0" \\
	"boot_wild=oriole_usb 5; run pmos_map; " \\
		"load blkmap 0:${wild_part} ${kernel_comp_addr_r} vmlinuz && " \\
		"unlz4l ${kernel_comp_addr_r} ${kernel_addr_r} ${filesize} && " \\
		"load blkmap 0:${wild_part} ${ramdisk_addr_r} initramfs && " \\
		"setenv rd_size ${filesize} && " \\
		"load blkmap 0:${wild_part} ${fdt_addr_r} gs101-oriole.dtb && " \\
		"load blkmap 0:${wild_part} ${kernel_comp_addr_r} cmdline.env && " \\
		"env import -t ${kernel_comp_addr_r} ${filesize} wild_bootargs && " \\
		"if test ${wild_part} = 2; then setenv wild_slot _b; else setenv wild_slot _a; fi; " \\
		"setenv wild_bootargs \\"${wild_bootargs} androidboot.slot_suffix=${wild_slot}\\" && " \\
		"if test -n \\"${wild_verbose}\\"; then " \\
		"setenv wild_bootargs \\"${wild_bootargs} loglevel=7 panic=0 systemd.show_status=1 " \\
		"fbcon=vc:1-6 plymouth.enable=0\\"; fi; " \\
		"booti ${kernel_addr_r} ${ramdisk_addr_r}:${rd_size} ${fdt_addr_r}\\0" \\
	"boot_wild_verbose=setenv wild_verbose 1; run boot_wild\\0" \\
	"bootmenu_0=Wild OS (slot partition " __stringify(WILD_SLOT_PART) ")=run boot_wild\\0" \\
'''
menu = menu[:start] + wild + "\n".join(renumbered) + "\n" + menu[end:]
# Straight into Wild OS; the menu (verbose boot, the other entries) only
# when that boot fails, with the console back on so it can be read.
old_bootcmd = '\t"bootcmd=bootmenu 30\\0"'
if old_bootcmd not in menu:
    sys.exit(f"{H}: expected text not found: {old_bootcmd!r}")
menu = menu.replace(old_bootcmd, '\t"bootcmd=run boot_wild; setenv silent; bootmenu 30\\0"')
open(H, "w").write(menu)

# Silent from power on: the stock bootloader's buffered banner, U-Boot's own
# messages and "Starting kernel" all stay off the panel. Only U-Boot is
# silenced; the kernel's console is the command line's business. No autoboot
# countdown and no key check: a held or released button at that moment used
# to drop to a command prompt the phone has no keyboard for.
edit("configs/oriole_defconfig", "CONFIG_BOOTDELAY=0\n", '''CONFIG_BOOTDELAY=-2
CONFIG_SILENT_CONSOLE=y
CONFIG_SILENT_U_BOOT_ONLY=y
CONFIG_SILENT_CONSOLE_UPDATE_ON_SET=y
CONFIG_BMP_24BPP=y
''')

# The logo: the W where Plymouth puts it, drawn once as the display comes up.
# U-Boot's own logo sat in the top right corner and was redrawn over every
# frame; the menu clears the screen itself if it is ever needed.
x, y = logo.write_bmp("drivers/video/u_boot_logo.bmp", 1080)
with open("include/wild_logo.h", "w") as f:
    f.write("/* Generated by devices/google-oriole/u-boot/wildify.py */\n"
            f"#define WILD_LOGO_X {x}\n#define WILD_LOGO_Y {y}\n")
edit("drivers/video/video-uclass.c", "#include <video_console.h>\n",
     "#include <video_console.h>\n#include <wild_logo.h>\n")
edit("drivers/video/video-uclass.c",
     "\tret = video_bmp_display(dev, map_to_sysmem(data), -4, 4, true);",
     "\tret = video_bmp_display(dev, map_to_sysmem(data), WILD_LOGO_X, WILD_LOGO_Y, false);")
edit(C, '''void board_video_sync(void)
{
	static bool busy;
	struct udevice *vid;

	/* keep the U-Boot logo in the top right corner over menus and text */
	if (!busy && !uclass_first_device_err(UCLASS_VIDEO, &vid)) {
		busy = true;
		video_bmp_display(vid, map_to_sysmem(video_get_u_boot_logo()),
				  -4, 4, true);
		busy = false;
	}
	oriole_kick();
}''', '''void board_video_sync(void)
{
	oriole_kick();
}''')

# Nothing in our tree refers to the stock tree's phandles, and the stock
# numbers collide with ours.
edit(C, '''		if (!val || !strcmp(name, "linux,initrd-start") ||
		    !strcmp(name, "linux,initrd-end"))''', '''		if (!val || !strcmp(name, "linux,initrd-start") ||
		    !strcmp(name, "linux,initrd-end") ||
		    !strcmp(name, "phandle") || !strcmp(name, "linux,phandle"))''')
print("patched")
