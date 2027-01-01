#!/bin/sh
# Unpack a boot.img built by build-bootimg.sh.
#
# A boot.img is NOT a filesystem: it is an Android boot image holding the
# kernel, the (gzipped cpio) initramfs and the command line. "mount" on it
# always fails with "unknown filesystem"; use this script instead.
#
# Usage:
#   ./unpack-bootimg.sh [boot.img] [output-dir]
#
# Defaults: img-out/boot.img -> img-out/bootimg-unpacked/
#
# The output directory gets:
#   zImage        the kernel alone
#   appended.dtb  the device tree that was appended after the kernel
#   ramdisk       the gzipped cpio
#   rootfs/       the ramdisk extracted (the real root filesystem)
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
IMG="${1:-$DIR/img-out/boot.img}"
OUT="${2:-$DIR/img-out/bootimg-unpacked}"

[ -f "$IMG" ] || { echo "no such boot image: $IMG" >&2; exit 1; }
command -v unpack_bootimg >/dev/null || {
	echo "unpack_bootimg not installed (android-tools / android-sdk-libsparse-utils)" >&2
	exit 1
}
command -v cpio >/dev/null || { echo "cpio not installed" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT"
unpack_bootimg --boot_img "$IMG" --out "$OUT" >/dev/null

# The kernel still has the DTB appended at its end (byte 0x2c is the zImage
# end offset). Split it so both parts can be inspected or reused.
python3 - "$OUT" <<'PY'
import os, struct, sys
out = sys.argv[1]
kernel = os.path.join(out, "kernel")
if not os.path.exists(kernel):
    sys.exit(0)
data = open(kernel, "rb").read()
edata = struct.unpack("<I", data[0x2c:0x30])[0] if len(data) > 0x30 else 0
if 0 < edata < len(data) and data[edata:edata + 4] == b"\xd0\x0d\xfe\xed":
    open(os.path.join(out, "zImage"), "wb").write(data[:edata])
    open(os.path.join(out, "appended.dtb"), "wb").write(data[edata:])
    os.unlink(kernel)
    print(f"kernel split: zImage {edata} bytes, appended.dtb {len(data) - edata} bytes")
else:
    os.rename(kernel, os.path.join(out, "zImage"))
    print("kernel has no appended DTB")
PY

if [ -s "$OUT/ramdisk" ]; then
	mkdir -p "$OUT/rootfs"
	( cd "$OUT/rootfs" && gzip -dc "$OUT/ramdisk" | cpio -idm --no-absolute-filenames 2>/dev/null )
	RAMDISK_INFO="$OUT/ramdisk -> $OUT/rootfs"
else
	RM_INITRAMFS=1
	RAMDISK_INFO="none (rootfs mode: kernel mounts the external / partition)"
fi

echo "unpacked $IMG"
echo "  kernel + dtb : $OUT/zImage $OUT/appended.dtb"
echo "  ramdisk      : $RAMDISK_INFO"
