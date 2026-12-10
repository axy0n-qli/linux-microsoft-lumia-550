#!/bin/sh
# Build a microSD image that the Lumia 550 lk can boot.
#
# Layout: MBR + one ext2 partition starting at 1 MiB, holding boot.img at its
# root. app/aboot/fs_boot.c in the lk under ../boot/ only understands ext2
# and only looks for boot.img in the root directory of a partition.
#
# Usage:
#   ./make-sd-image.sh              # writes out/cheip-saimaa-sd.img
#   SIZE_MB=512 ./make-sd-image.sh
#   DISK=/dev/sdX ./make-sd-image.sh --write   # DESTRUCTIVE, asks first
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$DIR/img-out}"
SIZE_MB="${SIZE_MB:-256}"
IMG="$OUT/cheip-saimaa-sd.img"

log() { echo "make-sd-image: $*" >&2; }

[ "$SIZE_MB" -ge 32 ] || { echo "SIZE_MB must be at least 32" >&2; exit 1; }

# Build (or rebuild) boot.img first.
"$DIR/build-bootimg.sh"

command -v mke2fs >/dev/null || { echo "mke2fs (e2fsprogs) is required" >&2; exit 1; }
command -v sfdisk >/dev/null || { echo "sfdisk (util-linux) is required" >&2; exit 1; }

PART_MB=$((SIZE_MB - 1))
PART_SECTORS=$((PART_MB * 2048))
START=2048

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/stage"
cp "$OUT/boot.img" "$WORK/stage/boot.img"

# The partition itself, formatted ext2 and populated in one pass.
dd if=/dev/zero of="$WORK/part.img" bs=1M count="$PART_MB" status=none
mke2fs -q -t ext2 -F -L CHEIP -E root_owner=0:0 -O ^resize_inode,^dir_index,^ext_attr \
	-d "$WORK/stage" "$WORK/part.img" "$((PART_MB * 1024))"
# mke2fs -d keeps the host ownership of the files it copies; the bootloader
# does not care, but make the card look like a system one anyway.
debugfs -w -R "set_inode_field /boot.img uid 0" "$WORK/part.img" >/dev/null 2>&1 || true
debugfs -w -R "set_inode_field /boot.img gid 0" "$WORK/part.img" >/dev/null 2>&1 || true

# MBR with a single Linux partition at 1 MiB.
dd if=/dev/zero of="$IMG" bs=1M count="$SIZE_MB" status=none
sfdisk --no-tell-kernel "$IMG" >/dev/null <<EOF
label: dos
start=$START, size=$PART_SECTORS, type=83, bootable
EOF
dd if="$WORK/part.img" of="$IMG" bs=512 seek="$START" conv=notrunc status=none

log "wrote $IMG ($(du -h "$IMG" | cut -f1))"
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
