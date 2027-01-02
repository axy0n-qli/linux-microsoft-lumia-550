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
# Rootfs variants (rootfs/<variant>, selected with -r or in the menu):
#
#   minimal   BusyBox + bash + neofetch userspace (the default, bring-up)
#   alpine    Alpine Linux v3.25 (armv7 minirootfs) userspace, same kernel;
#             adds the "user" account next to root (both password "root"),
#             the 6.1.0-saimaa modules, growroot/resize2fs and a static
#             busybox providing telnetd (the Alpine busybox has no telnetd)
#   nuxel-debian13-armhf
#             Nuxel "Legacygeddon" Debian 13 (trixie) armhf userspace with
#             systemd + NetworkManager + Phosh; carries the same kernel
#             modules, WCNSS firmware and Synaptics touchscreen stack.
#             Accounts: root and quentin (both password "root"); the
#             rootfs is ~850 MiB, so this variant defaults to -s 2048.
#
# The minimal and alpine variants boot with telnetd on 172.16.42.1 (login:
# root or user, password "root"); nuxel uses systemd (console login on tty1,
# sshd, NetworkManager for Wi-Fi). All variants run growroot on first boot
# to expand / to the whole
# card.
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
#   saimaa-sd.img  two-partition MBR microSD installation:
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
#   ./build-img.sh              # interactive menu (variant, size, build/flash)
#   ./build-img.sh boot         # boot images + EFIESP payload only
#   ./build-img.sh sd           # everything, same as the default
#   ./build-img.sh -r alpine    # everything with the Alpine rootfs
#   ./build-img.sh -r alpine -s 512 -b 64
#   DISK=/dev/sdX ./build-img.sh --write      # build + flash (asks first)
#   ./build-img.sh -w /dev/sdX                # same, device as argument
#
# Environment:
#   OUT=dir            output directory (default: img-out)
#   DTB=file.dtb       device tree blob (default: firmware/dts/*saimaa*.dtb,
#                      then the rootfs dtbs, auto-detected)
#   ROOT_PARTUUID=id   PARTUUID of / (default: 5341494d-02)
#   SIZE_MB=n          SD image size in MiB (default: the minimum that fits
#                      the selected rootfs, rounded up to 128 MiB)
#   BOOT_MB=n          /boot partition size in MiB (default: 32)
#
# A board DTB for microsoft-saimaa is shipped in firmware/dts. If it is
# missing, auto-detection falls back to the Nokia MSM8909 DTBs: the image
# still builds, but the kernel will not come up on the 550 with those.
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
KERNEL="$DIR/kernel/zImage"
OUT="${OUT:-$DIR/img-out}"
ROOTFS_VARIANT="${ROOTFS_VARIANT:-}"
SIZE_MB="${SIZE_MB:-256}"
SIZE_SET=0
BOOT_MB="${BOOT_MB:-32}"
DISK_ID_HEX="5341494d"
ROOT_PARTUUID="${ROOT_PARTUUID:-5341494d-02}"
VARIANTS="minimal alpine nuxel-debian13-armhf"

log() { echo "build-img: $*" >&2; }
die() { echo "build-img: error: $*" >&2; exit 1; }

usage() {
	cat >&2 <<'EOF'
usage: ./build-img.sh [target] [options]

Builds the Lumia 550 install artifacts: boot images (ramdisk + rootfs),
the EFIESP payload (BootShim + LK) and the two-partition SD image.
Run without arguments for the interactive menu (rootfs variant, size,
build/flash choice and target device).

Targets (positional, non-interactive):
  boot    boot images + EFIESP payload only
  sd      everything (same as the default)
  all     everything (default)

Options:
  -r, --rootfs minimal|alpine|nuxel-debian13-armhf
                         rootfs variant (default: minimal)
  -s, --size MB                 SD image size in MiB (default: 256)
  -b, --boot-mb MB              /boot partition size in MiB (default: 32)
  -o, --out DIR                 output directory (default: img-out)
  -w, --write [DEV]             build everything, then flash the SD image
                                to DEV (asks for confirmation; DISK= works
                                too)
  -m, --menu                    force the interactive menu
  -h, --help                    this help
EOF
}

# --- arguments --------------------------------------------------------------------
ORIG_ARGC=$#
TARGET=all
WRITE=0
WRITE_DEV="${DISK:-}"
MENU=0
while [ $# -gt 0 ]; do
	case "$1" in
	boot|sd|all) TARGET="$1"; shift ;;
	-r|--rootfs) [ $# -ge 2 ] || die "$1 needs a value"; ROOTFS_VARIANT="$2"; shift 2 ;;
	-s|--size) [ $# -ge 2 ] || die "$1 needs a value"; SIZE_MB="$2"; SIZE_SET=1; shift 2 ;;
	-b|--boot-mb) [ $# -ge 2 ] || die "$1 needs a value"; BOOT_MB="$2"; shift 2 ;;
	-o|--out) [ $# -ge 2 ] || die "$1 needs a value"; OUT="$2"; shift 2 ;;
	-t|--target) [ $# -ge 2 ] || die "$1 needs a value"; TARGET="$2"; shift 2 ;;
	-w|--write)
		WRITE=1
		case "${2:-}" in
		'') ;;
		-*) ;;
		*) WRITE_DEV="$2"; shift ;;
		esac
		shift
		;;
	-m|--menu) MENU=1; shift ;;
	-h|--help) usage; exit 0 ;;
	*) usage; die "unknown argument '$1'" ;;
	esac
done

# --- interactive menu ---------------------------------------------------------------
list_devices() {
	echo "Available block devices:"
	if command -v lsblk >/dev/null 2>&1; then
		lsblk -dn -p -o NAME,SIZE,TYPE,MODEL 2>/dev/null |
			awk '$3 == "disk" { print "  " $0 }'
	else
		for d in /sys/block/*; do
			name="${d#/sys/block/}"
			case "$name" in loop*|ram*|zram*|dm-*|sr*) continue ;; esac
			sectors=$(cat "$d/size" 2>/dev/null || echo 0)
			printf "  /dev/%s  %s MiB\n" "$name" $((sectors / 2048))
		done
	fi
}

run_menu() {
	echo "=== build-img.sh : Lumia 550 image builder ==="
	echo
	echo "Rootfs variant:"
	echo "  1) minimal  (BusyBox + bash + neofetch)   [default]"
	echo "  2) alpine   (Alpine Linux v3.25 userspace)"
	echo "  3) nuxel    (Debian 13 + systemd + Phosh)"
	printf "Choice [1]: "
	read -r ans
	case "$ans" in
	2|alpine) ROOTFS_VARIANT=alpine ;;
	3|nuxel*) ROOTFS_VARIANT=nuxel-debian13-armhf ;;
	*) ROOTFS_VARIANT=minimal ;;
	esac
	echo
	echo "What to build?"
	echo "  1) everything: boot images + EFIESP payload + SD image   [default]"
	echo "  2) boot images + EFIESP payload only (no SD image)"
	echo "  3) everything, then flash the SD image to a card"
	printf "Choice [1]: "
	read -r ans
	case "$ans" in
	2) TARGET=boot ;;
	3) TARGET=all; WRITE=1 ;;
	*) TARGET=all ;;
	esac
	if [ "$TARGET" != boot ]; then
		echo
		printf "SD image size in MiB [default: minimum that fits the rootfs]: "
		read -r ans
		case "$ans" in
		''|*[!0-9]*) ;;
		*) SIZE_MB="$ans"; SIZE_SET=1 ;;
		esac
		printf "/boot partition size in MiB [32]: "
		read -r ans
		case "$ans" in
		''|*[!0-9]*) ;;
		*) BOOT_MB="$ans" ;;
		esac
	fi
	if [ "$WRITE" = 1 ]; then
		echo
		list_devices
		printf "Device to flash (e.g. /dev/sdb): "
		read -r ans
		WRITE_DEV="$ans"
	fi
}

if [ "$MENU" = 1 ] || [ "$ORIG_ARGC" -eq 0 ]; then
	run_menu
fi

# --- validate -------------------------------------------------------------------------
ROOTFS_VARIANT="${ROOTFS_VARIANT:-minimal}"
case " $VARIANTS " in
*" $ROOTFS_VARIANT "*) ;;
*) die "unknown rootfs variant '$ROOTFS_VARIANT' (expected: $VARIANTS)" ;;
esac
ROOTFS="$DIR/rootfs/$ROOTFS_VARIANT"
[ -d "$ROOTFS" ] || die "rootfs variant '$ROOTFS_VARIANT' not found ($ROOTFS)"
# Default the SD image size to the minimum that fits the selected rootfs
# (unless -s or the menu gave one): /boot + 1 MiB gap + rootfs + 64 MiB
# headroom, rounded up to 128 MiB. growroot still expands / to the whole
# card on first boot, so the image only needs to hold the rootfs.
ROOTFS_MB=$(du -sm "$ROOTFS" | cut -f1)
if [ "$SIZE_SET" = 0 ]; then
	NEEDED=$((BOOT_MB + 1 + ROOTFS_MB + 64))
	SIZE_MB=$(( (NEEDED + 127) / 128 * 128 ))
	log "rootfs '$ROOTFS_VARIANT' is ${ROOTFS_MB} MiB: SIZE_MB defaulted to $SIZE_MB (minimum that fits; pass -s to override)"
fi
SD_IMG="$OUT/saimaa-sd.img"
# Keep the big nuxel image under its own name so it does not clobber the
# default (minimal) saimaa-sd.img.
[ "$ROOTFS_VARIANT" = "nuxel-debian13-armhf" ] && SD_IMG="$OUT/saimaa-sd-nuxel.img"

case "$SIZE_MB" in
''|*[!0-9]*) die "SIZE_MB must be an integer (MiB)" ;;
esac
case "$BOOT_MB" in
''|*[!0-9]*) die "BOOT_MB must be an integer (MiB)" ;;
esac
[ "$BOOT_MB" -ge 16 ] || die "BOOT_MB must be at least 16 MiB"
ROOT_MB=$((SIZE_MB - 1 - BOOT_MB))
[ "$ROOT_MB" -ge 64 ] || die "SIZE_MB too small: need at least 1 + BOOT_MB + 64 MiB"
[ "$ROOT_MB" -ge $((ROOTFS_MB + 32)) ] ||
	die "rootfs '$ROOTFS_VARIANT' needs ~$((ROOTFS_MB + 32)) MiB for / (got $ROOT_MB; use a bigger -s)"

[ -f "$KERNEL" ] || die "kernel/zImage not found"
# PID 1 entry point: minimal/alpine ship a top-level init (a real script or
# a symlink chain ending in /bin/busybox, an absolute link that only resolves
# inside the target rootfs, hence the -L case); nuxel uses systemd via
# /sbin/init (the kernel command line already says init=/sbin/init).
if [ "$ROOTFS_VARIANT" = "nuxel-debian13-armhf" ]; then
	[ -x "$ROOTFS/sbin/init" ] || [ -L "$ROOTFS/sbin/init" ] ||
		die "$ROOTFS/sbin/init is missing"
	[ -x "$ROOTFS/usr/lib/systemd/systemd" ] ||
		die "systemd missing from the nuxel rootfs"
else
	if [ ! -x "$ROOTFS/init" ] && [ ! -L "$ROOTFS/init" ]; then
		die "$ROOTFS/init is missing or not executable"
	fi
	[ -x "$ROOTFS/bin/busybox" ] || die "$ROOTFS/bin/busybox missing or not executable"
fi
MODDIR="$ROOTFS/lib/modules/$(ls "$ROOTFS/lib/modules" | head -n 1)"
[ -d "$MODDIR" ] || die "no modules under $ROOTFS/lib/modules"
for c in mkbootimg readelf python3 cpio; do
	command -v "$c" >/dev/null || die "$c not installed"
done
log "rootfs variant: $ROOTFS_VARIANT ($ROOTFS)"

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

# --- device tree ------------------------------------------------------------------------
# Prefer a board-specific DTB (saimaa). If none is present, fall back to any
# DTB placed in firmware/dts or the rootfs dtbs (the Nokia ones are kept as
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

WORK="$(mktemp -d -p "${TMPDIR:-/var/tmp}")"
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

# --- boot images ------------------------------------------------------------------------
# build_bootimg <ramdisk|rootfs>: assemble one boot container. The ramdisk mode
# packs the selected rootfs/ into a gzipped newc initramfs (self-contained,
# bootable from fastboot or SD); the rootfs mode omits it and points the kernel
# at the ext4 / partition of the SD card.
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
variant:  $ROOTFS_VARIANT ($ROOTFS)
chain:    UEFI -> resetphone.efi (BootShim) -> emmc_appsboot.mbn (LK) -> boot.img
kernel:   $KERNEL + appended $DTB
rootfs:   $rootfs_info
cmdline:  $cmdline
image:    $OUT/$name ($(wc -c < "$OUT/$name") bytes), LK expects the name boot.img
EOF
	log "wrote $OUT/$name ($build_mode mode, $ROOTFS_VARIANT rootfs)"
}

# --- EFIESP install payload ---------------------------------------------------------------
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

# --- two-partition SD image -------------------------------------------------------------------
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
	cp -a "$ROOTFS/." "$WORK/sd-root/"
	find "$WORK/sd-root" \( -name .gitkeep -o -name .gitignore \) -type f -delete
	# /init is the PID 1 of the initramfs image; a real root uses /sbin/init
	# (BusyBox init, which runs /etc/init.d/rcS from /etc/inittab).
	rm -f "$WORK/sd-root/init"
	truncate -s "${ROOT_MB}M" "$WORK/root-part.img"
	fakeroot -- env STAGE="$WORK/sd-root" IMG="$WORK/root-part.img" sh -c '
		chown -R 0:0 "$STAGE"
		# nuxel: keep the quentin user home writable by uid 1000 (the
		# blanket chown above would make it root-owned).
		[ -d "$STAGE/home/quentin" ] && chown -R 1000:1000 "$STAGE/home/quentin"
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

# --- main --------------------------------------------------------------------------------------
if [ "$WRITE" = 1 ] && [ "$TARGET" = boot ]; then
	log "--write needs the SD image; building everything instead of 'boot'"
	TARGET=all
fi

case "$TARGET" in
boot)
	if [ "$ROOTFS_VARIANT" != "nuxel-debian13-armhf" ]; then
		build_bootimg ramdisk
	else
		log "nuxel: skipping the ramdisk boot.img (~900 MiB rootfs does not fit the phone's RAM; SD boot only)"
	fi
	build_bootimg rootfs
	stage_efiesp
	;;
sd|all)
	if [ "$ROOTFS_VARIANT" != "nuxel-debian13-armhf" ]; then
		build_bootimg ramdisk
	else
		log "nuxel: skipping the ramdisk boot.img (~900 MiB rootfs does not fit the phone's RAM; SD boot only)"
	fi
	build_bootimg rootfs
	stage_efiesp
	build_sd_image
	;;
*)
	die "unknown target '$TARGET' (expected boot, sd or all)"
	;;
esac

if [ "$WRITE" = 1 ]; then
	[ -n "$WRITE_DEV" ] || die "no flash device: use --write DEV or DISK=/dev/sdX"
	echo "This erases EVERYTHING on $WRITE_DEV." >&2
	printf "Type the device name again to continue: " >&2
	read -r answer
	[ "$answer" = "$WRITE_DEV" ] || { echo "cancelled" >&2; exit 1; }
	sudo dd if="$SD_IMG" of="$WRITE_DEV" bs=4M conv=fsync status=progress
	sync
	log "done; put the card in the phone"
fi

log "artifacts:"
for f in "$OUT/boot.img" "$OUT/boot-rootfs.img" "$SD_IMG"; do
	[ -f "$f" ] || continue
	log "  $f ($(wc -c < "$f") bytes)"
	sha256sum "$f" >&2
done
