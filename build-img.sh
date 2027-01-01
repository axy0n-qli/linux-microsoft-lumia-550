#!/bin/sh
# Build every install artifact for the Lumia 550 (microsoft-saimaa).
#
# The Lumia is a Windows Phone, not an Android device. Its chain is:
#
#   UEFI -> resetphone.efi (BootShim, EFI) -> emmc_appsboot.mbn (LK, ARM ELF)
#        -> boot.img -> Linux
#
# BootShim is an EFI application: it cannot read boot.img. It only copies the
# LK ELF to its entry point; LK is the component that parses the boot images
# this script builds (app/aboot/aboot.c). The files keep the Android boot-image
# *format* because that is what LK understands, but nothing on the phone is
# Android.
#
# LK in boot/ (ermproject/msm8909-lk2nd, target msm8909) boots a file named
# boot.img from the ext2 filesystem at the root of the microSD
# (app/aboot/fs_boot.c). It has no extlinux support and it expects the device
# tree appended to the kernel, not a QCDT table, so this script appends the
# DTB to zImage (CONFIG_ARM_APPENDED_DTB=y) and wraps it in a boot container
# with the addresses LK forces (kernel 0x80008000, ramdisk 0x82000000, tags
# 0x81E00000).
#
# Artifacts (in img-out/ by default):
#
#   boot.img             ramdisk boot image: kernel + appended DTB + gzipped
#                        rootfs/ initramfs. Self-contained; used by
#                        `fastboot boot` for card-less tests.
#   boot-rootfs.img      rootfs boot image: kernel + appended DTB, no
#                        initramfs, root=PARTUUID=5341494d-02 rootfstype=ext4
#                        rootwait rw init=/sbin/init. Stored as /boot/boot.img
#                        on the microSD (p1).
#   cheip-saimaa-sd.img  two-partition MBR microSD installation:
#                        p1 /boot ext2 (SAIMAA_BOOT) holding boot-rootfs.img
#                        as boot.img, p2 / ext4 (SAIMAA_ROOT) with the full
#                        rootfs. Deterministic disk signature 0x5341494d ->
#                        PARTUUIDs 5341494d-01/-02. On first boot,
#                        rootfs/usr/sbin/growroot rewrites MBR p2 to the end
#                        of the actual card and resizes the mounted ext4 root
#                        online, so / uses all free space on any card >= the
#                        image size.
#   efiesp/              BootShim (resetphone.efi) + LK (emmc_appsboot.mbn)
#                        staged with the names the firmware expects, ready to
#                        copy to the EFIESP partition (INSTALL.md section 4).
#                        Nothing here is flashed: the payload is only laid out.
#
# Usage:
#   ./build-img.sh              # everything (default)
#   ./build-img.sh boot         # boot images + EFIESP staging only
#   ./build-img.sh sd           # everything, same as the default
#   ./build-img.sh --write      # everything, then write the SD image to
#                               # DISK=/dev/sdX (DESTRUCTIVE, asks first)
#
# Environment:
#   OUT=dir            output directory (default: img-out)
#   DTB=file.dtb       device tree blob (default: firmware/dts/*saimaa*.dtb,
#                      then rootfs/boot/dtbs/, auto-detected)
#   ROOT_PARTUUID=id   PARTUUID of / (default: 5341494d-02)
#   SIZE_MB=n          SD image size in MiB (default: 256)
#   BOOT_MB=n          /boot partition size in MiB (default: 32)
#
# A board DTB for microsoft-saimaa is shipped in firmware/dts. If it is
# missing, auto-detection falls back to the Nokia MSM8909 DTBs: the image
# still builds, but the kernel will not come up on the 550 with those.
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOTFS="$DIR/rootfs"
KERNEL="$DIR/kernel/zImage"
OUT="${OUT:-$DIR/img-out}"
ROOT_PARTUUID="${ROOT_PARTUUID:-5341494d-02}"
SIZE_MB="${SIZE_MB:-256}"
BOOT_MB="${BOOT_MB:-32}"
DISK_ID_HEX="5341494d"
SD_IMG="$OUT/cheip-saimaa-sd.img"

log() { echo "build-img: $*" >&2; }
die() { echo "build-img: error: $*" >&2; exit 1; }

# --- arguments ------------------------------------------------------------------
TARGET=all
WRITE=0
for arg in "$@"; do
	case "$arg" in
	boot|sd|all) TARGET="$arg" ;;
	--write) WRITE=1 ;;
	-h|--help)
		echo "usage: ./build-img.sh [boot|sd|all] [--write]" >&2
		echo "  builds the boot images (ramdisk + rootfs), the EFIESP payload" >&2
		echo "  and the two-partition SD image; see the header of this script." >&2
		exit 0
		;;
	*) die "unknown argument '$arg' (expected boot, sd, all or --write)" ;;
	esac
done

case "$SIZE_MB" in
''|*[!0-9]*) die "SIZE_MB must be an integer (MiB)" ;;
esac
case "$BOOT_MB" in
''|*[!0-9]*) die "BOOT_MB must be an integer (MiB)" ;;
esac
[ "$BOOT_MB" -ge 16 ] || die "BOOT_MB must be at least 16 MiB"
ROOT_MB=$((SIZE_MB - 1 - BOOT_MB))
[ "$ROOT_MB" -ge 64 ] || die "SIZE_MB too small: need at least 1 + BOOT_MB + 64 MiB"

[ -f "$KERNEL" ] || die "kernel/zImage not found"
[ -d "$ROOTFS" ] || die "rootfs/ not found"
[ -x "$ROOTFS/init" ] || die "rootfs/init is not executable"
MODDIR="$ROOTFS/lib/modules/$(ls "$ROOTFS/lib/modules" | head -n 1)"
[ -d "$MODDIR" ] || die "no modules under rootfs/lib/modules"
for c in mkbootimg readelf python3 cpio; do
	command -v "$c" >/dev/null || die "$c not installed"
done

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

# --- device tree ----------------------------------------------------------------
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

# --- boot images ------------------------------------------------------------------
# build_bootimg <ramdisk|rootfs>: assemble one boot container. The ramdisk mode
# packs rootfs/ into a gzipped newc initramfs (self-contained, bootable from
# fastboot or SD); the rootfs mode omits it and points the kernel at the ext4
# / partition of the SD card.
build_bootimg() {
	build_mode="$1"
	case "$build_mode" in
	ramdisk) name="boot.img" ;;
	rootfs) name="boot-rootfs.img" ;;
	*) die "unknown build mode '$build_mode'" ;;
	esac

	set -- \
		--kernel "$WORK/zImage-dtb" \
		--base 0x80000000 \
		--kernel_offset 0x00008000 \
		--ramdisk_offset 0x02000000 \
		--tags_offset 0x01e00000 \
		--pagesize 2048 \
		--header_version 0

	if [ "$build_mode" = ramdisk ]; then
		# newc cpio, root-owned, reproducible enough for a bring-up image.
		# .gitkeep/.gitignore only exist so git keeps the empty directories:
		# they must not ship in the image (the directories are still packed).
		( cd "$ROOTFS" && LC_ALL=C find . \
			\( -name .gitkeep -o -name .gitignore -o -name .git \) -prune -o \
			-print0 | cpio --null -o -H newc --owner 0:0 2>/dev/null ) \
			| gzip -9 > "$WORK/initramfs.cpio.gz"
		cmdline="console=tty0 console=ttyMSM0,115200n8 loglevel=7 ignore_loglevel rdinit=/init panic=10"
		set -- "$@" --ramdisk "$WORK/initramfs.cpio.gz"
		rootfs_info="$ROOTFS (BusyBox + bash, modules, initramfs)"
	else
		# No initramfs: the kernel mounts the ext4 / partition directly. The
		# PARTUUID is the MBR disk signature (0x5341494d) + partition number 2.
		cmdline="console=tty0 console=ttyMSM0,115200n8 loglevel=7 ignore_loglevel root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4 rootwait rw init=/sbin/init panic=10"
		rootfs_info="external / (no initramfs): root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4"
	fi

	mkbootimg "$@" --cmdline "$cmdline" -o "$OUT/$name"

	info="$OUT/boot-info.txt"
	if [ "$build_mode" = rootfs ]; then
		info="$OUT/boot-rootfs-info.txt"
	fi
	cat > "$info" <<EOF
mode:     $build_mode
chain:    UEFI -> resetphone.efi (BootShim) -> emmc_appsboot.mbn (LK) -> boot.img
kernel:   $KERNEL + appended $DTB
rootfs:   $rootfs_info
cmdline:  $cmdline
image:    $OUT/$name ($(wc -c < "$OUT/$name") bytes), LK expects the name boot.img
EOF
	log "wrote $OUT/$name ($build_mode mode)"
}

# --- EFIESP install payload -------------------------------------------------------
stage_efiesp() {
	# The UEFI runs resetphone.efi (BootShim) on volume-down; BootShim then
	# loads emmc_appsboot.mbn from the root of the same FAT volume. Stage both
	# files with the names the firmware expects so installing them is a
	# straight copy of this directory.
	if [ -f "$DIR/boot/BootShim.efi" ] && [ -f "$DIR/boot/lk_s.elf" ]; then
		check_bootshim_payload "$DIR/boot/lk_s.elf" ||
			die "boot/lk_s.elf does not satisfy BootShim (run ./boot/build-lk.sh)"
		mkdir -p "$OUT/efiesp"
		cp "$DIR/boot/BootShim.efi" "$OUT/efiesp/resetphone.efi"
		cp "$DIR/boot/lk_s.elf" "$OUT/efiesp/emmc_appsboot.mbn"
		log "staged EFIESP payload in $OUT/efiesp"
	else
		log "EFIESP payload not staged (boot/BootShim.efi or boot/lk_s.elf missing)"
	fi
}

# --- two-partition SD image ---------------------------------------------------------
build_sd_image() {
	for c in mke2fs sfdisk fakeroot e2fsck debugfs; do
		command -v "$c" >/dev/null || die "$c is required (needed for the SD image)"
	done

	# partition 1: ext2 /boot, holds the rootfs-mode boot.img
	mkdir -p "$WORK/sd-boot"
	cp "$OUT/boot-rootfs.img" "$WORK/sd-boot/boot.img"
	truncate -s "${BOOT_MB}M" "$WORK/boot-part.img"
	fakeroot -- env STAGE="$WORK/sd-boot" IMG="$WORK/boot-part.img" sh -c '
		chown -R 0:0 "$STAGE"
		mke2fs -q -t ext2 -F -L SAIMAA_BOOT -E root_owner=0:0 \
			-O ^resize_inode,^dir_index,^ext_attr -d "$STAGE" "$IMG"
	'

	# partition 2: ext4 /, populated with the complete rootfs
	mkdir -p "$WORK/sd-root"
	cp -a "$DIR/rootfs/." "$WORK/sd-root/"
	find "$WORK/sd-root" \( -name .gitkeep -o -name .gitignore \) -type f -delete
	# /init is the PID 1 of the initramfs image; a real root uses /sbin/init
	# (BusyBox init, which runs /etc/init.d/rcS from /etc/inittab).
	rm -f "$WORK/sd-root/init"
	truncate -s "${ROOT_MB}M" "$WORK/root-part.img"
	fakeroot -- env STAGE="$WORK/sd-root" IMG="$WORK/root-part.img" sh -c '
		chown -R 0:0 "$STAGE"
		mke2fs -q -t ext4 -F -L SAIMAA_ROOT -E root_owner=0:0 -d "$STAGE" "$IMG"
	'

	# sanity checks
	e2fsck -fn "$WORK/boot-part.img" >/dev/null ||
		die "boot partition failed e2fsck"
	e2fsck -fn "$WORK/root-part.img" >/dev/null ||
		die "root partition failed e2fsck"
	debugfs -R 'stat boot.img' "$WORK/boot-part.img" 2>/dev/null |
		grep -q 'Type: regular' || die "boot.img missing from /boot partition"
	debugfs -R 'stat sbin/init' "$WORK/root-part.img" 2>/dev/null |
		grep -q 'Type: symlink' || die "/sbin/init missing from / partition"
	debugfs -R 'stat etc/shadow' "$WORK/root-part.img" 2>/dev/null |
		grep -q 'User: *0' || die "/etc/shadow is not owned by root in / partition"
	debugfs -R 'stat usr/sbin/growroot' "$WORK/root-part.img" 2>/dev/null |
		grep -q 'Type: regular' || die "growroot missing from / partition"
	debugfs -R 'stat usr/sbin/resize2fs' "$WORK/root-part.img" 2>/dev/null |
		grep -q 'Type: regular' || die "resize2fs missing from / partition"

	# assemble the disk image
	BOOT_START=2048
	BOOT_SECTORS=$((BOOT_MB * 2048))
	ROOT_START=$((BOOT_START + BOOT_SECTORS))
	ROOT_SECTORS=$((SIZE_MB * 2048 - ROOT_START))

	dd if=/dev/zero of="$SD_IMG" bs=1M count="$SIZE_MB" status=none
	sfdisk --no-tell-kernel "$SD_IMG" >/dev/null <<EOF
label: dos
label-id: 0x$DISK_ID_HEX
unit: sectors
start=$BOOT_START, size=$BOOT_SECTORS, type=83, bootable
start=$ROOT_START, size=$ROOT_SECTORS, type=83
EOF
	dd if="$WORK/boot-part.img" of="$SD_IMG" bs=512 seek="$BOOT_START" conv=notrunc status=none
	dd if="$WORK/root-part.img" of="$SD_IMG" bs=512 seek="$ROOT_START" conv=notrunc status=none

	log "partition table:"
	sfdisk -d "$SD_IMG" | sed 's/^/  /' >&2
	log "wrote $SD_IMG ($(du -h "$SD_IMG" | cut -f1))"
	log "layout: p1 /boot ext2 SAIMAA_BOOT ${BOOT_MB} MiB, p2 / ext4 SAIMAA_ROOT ${ROOT_MB} MiB"
	log "first boot: growroot expands p2 and the ext4 root to fill the whole card"
	log "root cmdline: root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4 rootwait rw init=/sbin/init"
}

# --- main -----------------------------------------------------------------------------
case "$TARGET" in
boot)
	build_bootimg ramdisk
	build_bootimg rootfs
	stage_efiesp
	;;
sd|all)
	build_bootimg ramdisk
	build_bootimg rootfs
	stage_efiesp
	build_sd_image
	;;
esac

if [ "$WRITE" = 1 ]; then
	[ -n "${DISK:-}" ] || die "set DISK=/dev/sdX for --write"
	echo "This erases EVERYTHING on $DISK." >&2
	printf "Type the device name again to continue: " >&2
	read -r answer
	[ "$answer" = "$DISK" ] || { echo "cancelled" >&2; exit 1; }
	sudo dd if="$SD_IMG" of="$DISK" bs=4M conv=fsync status=progress
	sync
	log "done; put the card in the phone"
fi

log "artifacts:"
for f in "$OUT/boot.img" "$OUT/boot-rootfs.img" "$SD_IMG"; do
	[ -f "$f" ] || continue
	log "  $f ($(wc -c < "$f") bytes)"
	sha256sum "$f" >&2
done
