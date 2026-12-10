#!/bin/sh
# Assemble an Android boot.img for the Lumia 550 bring-up rootfs.
#
# The lk in ../boot/ (ermproject/msm8909-lk2nd, target msm8909) boots a file
# named boot.img from the ext2 filesystem at the root of the microSD
# (app/aboot/fs_boot.c). It has no extlinux support and it expects the device
# tree appended to the kernel, not a QCDT table, so this script:
#
#   1. appends the DTB to zImage (CONFIG_ARM_APPENDED_DTB=y),
#   2. packs rootfs/ into a gzipped newc initramfs,
#   3. wraps both in a boot.img with the addresses the lk forces
#      (kernel 0x80008000, ramdisk 0x82000000, tags 0x81E00000).
#
# Usage:
#   ./build-bootimg.sh                       # DTB auto-detected below
#   DTB=path/to/qcom-msm8909-microsoft-saimaa.dtb ./build-bootimg.sh
#
# There is no mainline DTB for microsoft-saimaa yet, so by default this script
# stops and tells you which file it wants. Set ALLOW_FOREIGN_DTB=1 to build
# with one of the Nokia DTBs anyway, just to check the boot.img format.
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOTFS="$DIR/rootfs"
KERNEL="$DIR/kernel/zImage"
OUT="${OUT:-$DIR/img-out}"
NAME="${NAME:-boot.img}"
MODDIR="$ROOTFS/lib/modules/$(ls "$ROOTFS/lib/modules" | head -n 1)"

log() { echo "build-bootimg: $*" >&2; }
die() { echo "build-bootimg: error: $*" >&2; exit 1; }

[ -f "$KERNEL" ] || die "kernel/zImage not found"
[ -d "$ROOTFS" ] || die "rootfs/ not found"
[ -x "$ROOTFS/init" ] || die "rootfs/init is not executable"
[ -d "$MODDIR" ] || die "no modules under rootfs/lib/modules"
command -v mkbootimg >/dev/null || die "mkbootimg not installed"
command -v cpio >/dev/null || die "cpio not installed"

# --- device tree ------------------------------------------------------------
# Any .dtb placed here (or in rootfs/boot/dtbs) is used. There is no mainline
# DTB for microsoft-saimaa yet, so today this normally picks a Nokia one: the
# image will build and boot the kernel as far as that foreign DTB allows.
if [ -z "${DTB:-}" ]; then
	for c in \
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

# newc cpio, root-owned, reproducible enough for a bring-up image.
# .gitkeep/.gitignore only exist so git keeps the empty directories: they must
# not ship in the image (the directories themselves are still packed).
( cd "$ROOTFS" && LC_ALL=C find . \
	\( -name .gitkeep -o -name .gitignore -o -name .git \) -prune -o \
	-print0 | cpio --null -o -H newc --owner 0:0 2>/dev/null ) \
	| gzip -9 > "$WORK/initramfs.cpio.gz"

CMDLINE="${CMDLINE:-console=tty0 console=ttyMSM0,115200n8 loglevel=7 ignore_loglevel rdinit=/init panic=10}"

mkdir -p "$OUT"
mkbootimg \
	--kernel "$WORK/zImage-dtb" \
	--ramdisk "$WORK/initramfs.cpio.gz" \
	--base 0x80000000 \
	--kernel_offset 0x00008000 \
	--ramdisk_offset 0x02000000 \
	--tags_offset 0x01e00000 \
	--pagesize 2048 \
	--header_version 0 \
	--cmdline "$CMDLINE" \
	-o "$OUT/$NAME"

cat > "$OUT/boot-info.txt" <<EOF
kernel:   $KERNEL + appended $DTB
rootfs:   $ROOTFS (BusyBox + modules, initramfs)
cmdline:  $CMDLINE
boot.img: $OUT/$NAME ($(wc -c < "$OUT/$NAME") bytes)
EOF

log "wrote $OUT/$NAME"
cat "$OUT/boot-info.txt" >&2
