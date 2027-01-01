#!/bin/sh
# Assemble the boot container that LK boots for the Lumia 550.
#
# The Lumia is a Windows Phone, not an Android device. Its chain is:
#
#   UEFI -> resetphone.efi (BootShim, EFI) -> emmc_appsboot.mbn (LK, ARM ELF)
#        -> boot.img -> Linux
#
# BootShim is an EFI application: it cannot read boot.img. It only copies the
# LK ELF to its entry point; LK is the component that parses what this script
# builds (app/aboot/aboot.c). The file keeps the Android boot-image *format*
# because that is what LK understands, but nothing on the phone is Android.
#
# LK in boot/ (ermproject/msm8909-lk2nd, target msm8909) boots a file named
# boot.img from the ext2 filesystem at the root of the microSD
# (app/aboot/fs_boot.c). It has no extlinux support and it expects the device
# tree appended to the kernel, not a QCDT table, so this script:
#
#   1. appends the DTB to zImage (CONFIG_ARM_APPENDED_DTB=y),
#   2. wraps the kernel in a boot container with the addresses LK forces
#      (kernel 0x80008000, ramdisk 0x82000000, tags 0x81E00000),
#   3. in the default ramdisk mode, also packs rootfs/ into a gzipped newc
#      initramfs (self-contained boot.img, bootable from fastboot or SD),
#   4. in rootfs mode, omits the initramfs and passes
#      root=PARTUUID=<disk-id>-02 rootfstype=ext4 rootwait rw so the kernel
#      mounts the ext4 / partition of the SD card directly,
#   5. stages boot/BootShim.efi + boot/lk_s.elf in img-out/efiesp/, ready to
#      copy to the EFIESP partition (step 4 of INSTALL.md).
#
# Booting boot.img from EFIESP directly is not possible: EFIESP is FAT and this
# LK only has an ext2 driver. Use the ext2 /boot partition on the microSD
# (make-sd-image.sh) or `fastboot boot img-out/boot.img` while LK is running.
#
# Usage:
#   ./build-bootimg.sh                       # ramdisk boot.img (DTB auto)
#   MODE=rootfs ./build-bootimg.sh           # boot-rootfs.img (external /)
#   DTB=path/to/qcom-msm8909-microsoft-saimaa.dtb ./build-bootimg.sh
#
# A board DTB for microsoft-saimaa is shipped in firmware/dts. If it is
# missing, auto-detection falls back to the Nokia MSM8909 DTBs: the image
# still builds, but the kernel will not come up on the 550 with those.
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOTFS="$DIR/rootfs"
KERNEL="$DIR/kernel/zImage"
OUT="${OUT:-$DIR/img-out}"
MODE="${MODE:-ramdisk}"
ROOT_PARTUUID="${ROOT_PARTUUID:-5341494d-02}"
MODDIR="$ROOTFS/lib/modules/$(ls "$ROOTFS/lib/modules" | head -n 1)"

log() { echo "build-bootimg: $*" >&2; }
die() { echo "build-bootimg: error: $*" >&2; exit 1; }

case "$MODE" in
ramdisk)
	NAME="${NAME:-boot.img}"
	;;
rootfs)
	NAME="${NAME:-boot-rootfs.img}"
	;;
*)
	die "unknown MODE '$MODE' (expected ramdisk or rootfs)"
	;;
esac

# BootShim copies only the LOAD segment that starts at the ELF entry point, and
# it copies p_memsz bytes from the file. A segment with p_filesz != p_memsz
# (for example a merged .bss) would make it read past the end of the file.
# boot/build-lk.sh enforces this when building; check it again before staging.
check_bootshim_payload() {
	elf="$1"
	entry="$(readelf -h "$elf" 2>/dev/null | awk '/Entry point address:/ { print $NF }')"
	[ -n "$entry" ] || return 1
	readelf -lW "$elf" 2>/dev/null | awk -v entry="$entry" '
		/^  LOAD/ {
			if ($3 != entry)
				next
			n++
			if ($4 != entry)          # p_vaddr == p_paddr (identity map)
				bad = 1
			if ($5 != $6 || $5 == 0)  # p_filesz == p_memsz, non-empty
				bad = 1
		}
		END { exit (n == 1 && !bad) ? 0 : 1 }
	'
}

[ -f "$KERNEL" ] || die "kernel/zImage not found"
[ -d "$ROOTFS" ] || die "rootfs/ not found"
if [ "$MODE" = ramdisk ]; then
	[ -x "$ROOTFS/init" ] || die "rootfs/init is not executable"
	[ -d "$MODDIR" ] || die "no modules under rootfs/lib/modules"
	command -v cpio >/dev/null || die "cpio not installed"
fi
command -v mkbootimg >/dev/null || die "mkbootimg not installed"
command -v readelf >/dev/null || die "readelf not installed (binutils)"

# --- device tree ------------------------------------------------------------
# Prefer a board-specific DTB (saimaa). If none is present, fall back to any
# DTB placed in firmware/dts or rootfs/boot/dtbs (the Nokia ones are kept as
# reference only: the 550 will not boot with them).
if [ -z "${DTB:-}" ]; then
	for c in \
		"$DIR"/firmware/dts/*saimaa*.dtb \
		"$ROOTFS"/boot/dtbs/*saimaa*.dtb \
		"$DIR"/firmware/dts/*.dtb \
		"$ROOTFS"/boot/dtbs/*.dtb; do
		[ -f "$c" ] && DTB="$c" && break
	done
fi
[ -n "${DTB:-}" ] && [ -f "$DTB" ] || die "DTB not found (set DTB=/path/to/file.dtb)"
log "device tree: $DTB"

# --- working files ----------------------------------------------------------
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The lk reads the appended-DTB offset from byte 0x2c of the zImage, so the
# DTB has to start exactly at the end of the zImage file.
python3 - "$KERNEL" "$DTB" <<'PY'
import struct, sys
kernel, dtb = sys.argv[1], sys.argv[2]
z = open(kernel, 'rb').read()
d = open(dtb, 'rb').read()
if z[0x24:0x28] != b'\x18\x28\x6f\x01':
    sys.exit(f"{kernel}: not an ARM zImage (bad magic at 0x24)")
edata = struct.unpack('<I', z[0x2c:0x30])[0]
if edata != len(z):
    sys.exit(f"{kernel}: image end 0x{edata:x} != file size 0x{len(z):x}; "
             "the appended DTB would not be found")
if d[:4] != b'\xd0\x0d\xfe\xed':
    sys.exit(f"{dtb}: not a device tree blob")
total = struct.unpack('>I', d[4:8])[0]
if total > len(d):
    sys.exit(f"{dtb}: truncated device tree ({total} > {len(d)})")
PY

cat "$KERNEL" "$DTB" > "$WORK/zImage-dtb"

mkdir -p "$OUT"

set -- \
	--kernel "$WORK/zImage-dtb" \
	--base 0x80000000 \
	--kernel_offset 0x00008000 \
	--ramdisk_offset 0x02000000 \
	--tags_offset 0x01e00000 \
	--pagesize 2048 \
	--header_version 0

if [ "$MODE" = ramdisk ]; then
	# newc cpio, root-owned, reproducible enough for a bring-up image.
	# .gitkeep/.gitignore only exist so git keeps the empty directories: they
	# must not ship in the image (the directories themselves are still packed).
	( cd "$ROOTFS" && LC_ALL=C find . \
		\( -name .gitkeep -o -name .gitignore -o -name .git \) -prune -o \
		-print0 | cpio --null -o -H newc --owner 0:0 2>/dev/null ) \
		| gzip -9 > "$WORK/initramfs.cpio.gz"
	CMDLINE="${CMDLINE:-console=tty0 console=ttyMSM0,115200n8 loglevel=7 ignore_loglevel rdinit=/init panic=10}"
	set -- "$@" --ramdisk "$WORK/initramfs.cpio.gz"
else
	# No initramfs: the kernel mounts the ext4 / partition directly. The
	# PARTUUID is the MBR disk signature (0x5341494d) + partition number 2,
	# matching make-sd-image.sh.
	CMDLINE="${CMDLINE:-console=tty0 console=ttyMSM0,115200n8 loglevel=7 ignore_loglevel root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4 rootwait rw init=/sbin/init panic=10}"
fi

mkbootimg "$@" --cmdline "$CMDLINE" -o "$OUT/$NAME"

# --- EFIESP install payload -------------------------------------------------
# The UEFI runs resetphone.efi (BootShim) on volume-down; BootShim then loads
# emmc_appsboot.mbn from the root of the same FAT volume. Stage both files with
# the names the firmware expects so installing them is a straight copy of this
# directory. Nothing here is flashed: the payload is only laid out.
if [ -f "$DIR/boot/BootShim.efi" ] && [ -f "$DIR/boot/lk_s.elf" ]; then
	check_bootshim_payload "$DIR/boot/lk_s.elf" ||
		die "boot/lk_s.elf does not satisfy BootShim (run ./boot/build-lk.sh)"
	mkdir -p "$OUT/efiesp"
	cp "$DIR/boot/BootShim.efi" "$OUT/efiesp/resetphone.efi"
	cp "$DIR/boot/lk_s.elf" "$OUT/efiesp/emmc_appsboot.mbn"
	EFIESP_INFO="$OUT/efiesp/resetphone.efi + $OUT/efiesp/emmc_appsboot.mbn"
	log "staged EFIESP payload in $OUT/efiesp"
else
	EFIESP_INFO="not staged (boot/BootShim.efi or boot/lk_s.elf missing)"
fi

if [ "$MODE" = ramdisk ]; then
	INFO="$OUT/boot-info.txt"
	ROOTFS_INFO="$ROOTFS (BusyBox + bash, modules, initramfs)"
else
	INFO="$OUT/boot-rootfs-info.txt"
	ROOTFS_INFO="external / (no initramfs): root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4"
fi

cat > "$INFO" <<EOF
mode:     $MODE
chain:    UEFI -> resetphone.efi (BootShim) -> emmc_appsboot.mbn (LK) -> boot.img
kernel:   $KERNEL + appended $DTB
rootfs:   $ROOTFS_INFO
cmdline:  $CMDLINE
image:    $OUT/$NAME ($(wc -c < "$OUT/$NAME") bytes), LK expects the name boot.img
efiesp:   $EFIESP_INFO
EOF

log "wrote $OUT/$NAME ($MODE mode)"
cat "$INFO" >&2
