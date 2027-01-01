#!/bin/sh
# Build a real microSD installation for the Lumia 550.
#
# Layout (MBR, deterministic disk signature 0x5341494d -> PARTUUIDs
# 5341494d-01 and 5341494d-02):
#
#   p1  /boot   ext2 (label SAIMAA_BOOT)  32 MiB, contains boot.img
#   p2  /       ext4 (label SAIMAA_ROOT)  the full root filesystem
#
# LK's app/aboot/fs_boot.c has no FAT driver: it mounts ext2 partitions only
# and looks for a file named boot.img in their root. That is why /boot is ext2
# (not FAT32 like an EFI system partition) and comes first. The boot.img in
# /boot is the rootfs-mode image built by `MODE=rootfs ./build-bootimg.sh`: it
# has no initramfs and boots with root=PARTUUID=5341494d-02 rootfstype=ext4
# rootwait rw, so the kernel mounts the ext4 / partition directly.
#
# The script also rebuilds the self-contained ramdisk image img-out/boot.img
# (kernel + DTB + initramfs) used by `fastboot boot` for card-less tests.
#
# The image is only as large as SIZE_MB (256 MiB by default). On first boot,
# rootfs/usr/sbin/growroot rewrites the MBR p2 size to the end of the actual
# card and resizes the mounted ext4 root online, so the root filesystem uses
# all free space on any card >= the image size.
#
# Usage:
#   ./make-sd-image.sh              # writes img-out/cheip-saimaa-sd.img
#   SIZE_MB=512 ./make-sd-image.sh  # larger /
#   BOOT_MB=64 ./make-sd-image.sh   # larger /boot
#   DISK=/dev/sdX ./make-sd-image.sh --write   # DESTRUCTIVE, asks first
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$DIR/img-out}"
SIZE_MB="${SIZE_MB:-256}"
BOOT_MB="${BOOT_MB:-32}"
DISK_ID_HEX="5341494d"
ROOT_PARTUUID="${ROOT_PARTUUID:-$DISK_ID_HEX-02}"
IMG="$OUT/cheip-saimaa-sd.img"

log() { echo "make-sd-image: $*" >&2; }
die() { echo "make-sd-image: error: $*" >&2; exit 1; }

case "$SIZE_MB" in
''|*[!0-9]*) die "SIZE_MB must be an integer (MiB)" ;;
esac
case "$BOOT_MB" in
''|*[!0-9]*) die "BOOT_MB must be an integer (MiB)" ;;
esac
[ "$BOOT_MB" -ge 16 ] || die "BOOT_MB must be at least 16 MiB"
ROOT_MB=$((SIZE_MB - 1 - BOOT_MB))
[ "$ROOT_MB" -ge 64 ] || die "SIZE_MB too small: need at least 1 + BOOT_MB + 64 MiB"

# Build both boot images:
#   img-out/boot.img         ramdisk (kernel + DTB + rootfs initramfs)
#   img-out/boot-rootfs.img  rootfs mode (kernel + DTB, root=PARTUUID=...)
"$DIR/build-bootimg.sh"
ROOT_PARTUUID="$ROOT_PARTUUID" MODE=rootfs "$DIR/build-bootimg.sh"

for c in mke2fs sfdisk fakeroot e2fsck debugfs; do
	command -v "$c" >/dev/null || die "$c is required"
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --- partition 1: ext2 /boot, holds the rootfs-mode boot.img ---------------
mkdir -p "$WORK/boot"
cp "$OUT/boot-rootfs.img" "$WORK/boot/boot.img"
truncate -s "${BOOT_MB}M" "$WORK/boot-part.img"
fakeroot -- env STAGE="$WORK/boot" IMG="$WORK/boot-part.img" sh -c '
	chown -R 0:0 "$STAGE"
	mke2fs -q -t ext2 -F -L SAIMAA_BOOT -E root_owner=0:0 \
		-O ^resize_inode,^dir_index,^ext_attr -d "$STAGE" "$IMG"
'

# --- partition 2: ext4 /, populated with the complete rootfs ---------------
mkdir -p "$WORK/root"
cp -a "$DIR/rootfs/." "$WORK/root/"
find "$WORK/root" \( -name .gitkeep -o -name .gitignore \) -type f -delete
# /init is the PID 1 of the initramfs image; a real root uses /sbin/init
# (BusyBox init, which runs /etc/init.d/rcS from /etc/inittab).
rm -f "$WORK/root/init"
truncate -s "${ROOT_MB}M" "$WORK/root-part.img"
fakeroot -- env STAGE="$WORK/root" IMG="$WORK/root-part.img" sh -c '
	chown -R 0:0 "$STAGE"
	mke2fs -q -t ext4 -F -L SAIMAA_ROOT -E root_owner=0:0 -d "$STAGE" "$IMG"
'

# --- sanity checks ----------------------------------------------------------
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

# --- assemble the disk image ------------------------------------------------
BOOT_START=2048
BOOT_SECTORS=$((BOOT_MB * 2048))
ROOT_START=$((BOOT_START + BOOT_SECTORS))
ROOT_SECTORS=$((SIZE_MB * 2048 - ROOT_START))

dd if=/dev/zero of="$IMG" bs=1M count="$SIZE_MB" status=none
sfdisk --no-tell-kernel "$IMG" >/dev/null <<EOF
label: dos
label-id: 0x$DISK_ID_HEX
unit: sectors
start=$BOOT_START, size=$BOOT_SECTORS, type=83, bootable
start=$ROOT_START, size=$ROOT_SECTORS, type=83
EOF
dd if="$WORK/boot-part.img" of="$IMG" bs=512 seek="$BOOT_START" conv=notrunc status=none
dd if="$WORK/root-part.img" of="$IMG" bs=512 seek="$ROOT_START" conv=notrunc status=none

log "partition table:"
sfdisk -d "$IMG" | sed 's/^/  /' >&2
log "wrote $IMG ($(du -h "$IMG" | cut -f1))"
log "layout: p1 /boot ext2 SAIMAA_BOOT ${BOOT_MB} MiB, p2 / ext4 SAIMAA_ROOT ${ROOT_MB} MiB"
log "first boot: growroot expands p2 and the ext4 root to fill the whole card"
log "root cmdline: root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4 rootwait rw init=/sbin/init"
log "artifacts:"
log "  $OUT/boot.img         ramdisk boot image (fastboot boot / card-less test)"
log "  $OUT/boot-rootfs.img  rootfs boot image (stored as /boot/boot.img on the card)"
log "write it to the card with:"
log "  sudo dd if=$IMG of=/dev/sdX bs=4M conv=fsync status=progress"

if [ "${1:-}" = "--write" ]; then
	[ -n "${DISK:-}" ] || { echo "set DISK=/dev/sdX for --write" >&2; exit 1; }
	echo "This erases EVERYTHING on $DISK." >&2
	printf "Type the device name again to continue: " >&2
	read -r answer
	[ "$answer" = "$DISK" ] || { echo "cancelled" >&2; exit 1; }
	sudo dd if="$IMG" of="$DISK" bs=4M conv=fsync status=progress
	sync
	log "done; put the card in the phone"
fi
