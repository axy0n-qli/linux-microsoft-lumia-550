#!/bin/sh
# Rebuild the LK bootloader for the Lumia 550 (microsoft-saimaa, MSM8909).
#
# The Lumia does not boot an Android `aboot`: its Qualcomm UEFI runs
# `resetphone.efi` when the phone starts with volume-down held, so the port
# replaces that file with BootShim (boot/BootShim.efi, imbushuo/boot-shim
# "elf-loader-pre3"). BootShim reads `emmc_appsboot.mbn` next to it, checks it
# is an ARM32 ELF, copies its LOAD segment to the ELF entry point and jumps.
#
# Therefore the download address is the *link address* of lk_s.elf. The stock
# msm8909 value is 0x8F600000 (where SBL normally loads aboot), but on a Lumia
# that slot holds the Windows UEFI, so the port links 6 MiB higher:
#
#     0x8F600000  stock msm8909 aboot slot (occupied by the UEFI)
#     0x8FC00000  +6 MiB, free DRAM, used by this port
#
# +6 MiB is the same delta the Lumia 1520 port uses (0x0F900000 -> 0x0FF00000).
# This has not been validated on a physical Lumia 550 yet. If BootShim prints
# "Fail: Invalid entry point" or "Failed to allocate memory for ELF payload",
# that address is taken on your firmware: rebuild with another one, 1 MiB
# aligned and below the 0x90100000 scratch area, for example:
#
#     MEMBASE=0x8fd00000 ./boot/build-lk.sh
#     MEMBASE=0x8f600000 ./boot/build-lk.sh   # stock slot, if it is free
#
# Usage:
#   ./boot/build-lk.sh
#   MEMBASE=0x8fd00000 ./boot/build-lk.sh
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$DIR/msm8909-lk2nd"
MEMBASE="${MEMBASE:-0x8fc00000}"
ROOTFS_LK="$DIR/../rootfs/boot/lk"

log() { echo "build-lk: $*" >&2; }
die() { echo "build-lk: error: $*" >&2; exit 1; }

# Normalise the address so it can be compared with readelf output.
MEMBASE_HEX="$(printf '0x%x' "$((MEMBASE))")"

[ -f "$SRC/makefile" ] || die "$SRC is missing (git submodule update --init boot/msm8909-lk2nd)"
command -v make >/dev/null || die "make is required"
command -v arm-none-eabi-gcc >/dev/null || die "arm-none-eabi-gcc is required"
command -v readelf >/dev/null || die "readelf (binutils) is required"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --- toolchain --------------------------------------------------------------
# Recent GCC (>= 14) turns several old-LK warnings into hard errors
# (implicit-function-declaration, int-conversion, return-mismatch, ...).
# Older GCC does not know those -Wno-error= options, so only add them when the
# compiler is new enough. A tiny wrapper keeps the build flags untouched.
GCC="$(command -v arm-none-eabi-gcc)"
GCC_MAJOR="$("$GCC" -dumpversion | cut -d. -f1)"
mkdir -p "$WORK/toolchain"
if [ "$GCC_MAJOR" -ge 14 ]; then
	cat > "$WORK/toolchain/arm-none-eabi-gcc" <<EOF
#!/bin/sh
exec "$GCC" \\
	-Wno-error=implicit-function-declaration \\
	-Wno-error=implicit-int \\
	-Wno-error=int-conversion \\
	-Wno-error=incompatible-pointer-types \\
	-Wno-error=return-mismatch \\
	-Wno-error=declaration-missing-parameter-type \\
	-Wno-error=builtin-declaration-mismatch \\
	"\$@"
EOF
else
	cat > "$WORK/toolchain/arm-none-eabi-gcc" <<EOF
#!/bin/sh
exec "$GCC" "\$@"
EOF
fi
chmod +x "$WORK/toolchain/arm-none-eabi-gcc"

# The rest of the tools are not touched, just exposed under the same prefix.
BINUTILS_DIR="$(dirname "$(command -v arm-none-eabi-ld)")"
for t in ld objcopy objdump nm ar as strip size c++filt; do
	ln -sf "$BINUTILS_DIR/arm-none-eabi-$t" "$WORK/toolchain/arm-none-eabi-$t"
done

# --- build ------------------------------------------------------------------
# -z max-page-size=0x10000 keeps one single PT_LOAD segment, which is what
# BootShim's loader understands (it only copies the LOAD whose paddr is the
# ELF entry point).
log "building lk for msm8909 at $MEMBASE_HEX"
make -C "$SRC" \
	TOOLCHAIN_PREFIX="$WORK/toolchain/arm-none-eabi-" \
	MEMBASE="$MEMBASE_HEX" \
	LDFLAGS="-gc-sections -z max-page-size=0x10000" \
	msm8909 >&2

OUT="$SRC/build-msm8909"
[ -f "$OUT/lk_s.elf" ] || die "build produced no lk_s.elf"

# --- checks BootShim cares about -------------------------------------------
ENTRY="$(readelf -h "$OUT/lk_s.elf" | awk '/Entry point address:/ { print $NF }')"
[ "$ENTRY" = "$MEMBASE_HEX" ] || die "lk_s.elf entry is $ENTRY, expected $MEMBASE_HEX"
LOADS="$(readelf -l "$OUT/lk_s.elf" | grep -c '^  LOAD')"
[ "$LOADS" = 1 ] || die "lk_s.elf has $LOADS LOAD segments; BootShim only loads one"
readelf -l "$OUT/lk_s.elf" | awk -v entry="$ENTRY" '/^  LOAD/ {
	if ($3 != $4) exit 1;      # VirtAddr must equal PhysAddr (identity map)
	if ($3 != entry) exit 1;   # must start at the ELF entry point
}' || die "lk_s.elf LOAD segment is not identity-mapped at the entry point"
arm-none-eabi-nm "$OUT/lk_s.elf" 2>/dev/null | grep -q 'fsboot_boot_first' \
	|| die "lk_s.elf is missing fsboot_boot_first (SD boot code not compiled in)"

# --- install ----------------------------------------------------------------
cp -f "$OUT/lk_s.elf" "$DIR/lk_s.elf"
cp -f "$OUT/lk_s.elf" "$DIR/emmc_appsboot.mbn"
cp -f "$OUT/lk" "$DIR/lk"
cp -f "$OUT/lk.bin" "$DIR/lk.bin"

if [ -d "$ROOTFS_LK" ]; then
	cp -f "$OUT/lk_s.elf" "$ROOTFS_LK/lk_s.elf"
	cp -f "$OUT/lk_s.elf" "$ROOTFS_LK/emmc_appsboot.mbn"
	cp -f "$OUT/lk.bin" "$ROOTFS_LK/lk.bin"
fi

log "wrote $DIR/lk_s.elf ($(wc -c < "$DIR/lk_s.elf") bytes, entry $ENTRY)"
log "BootShim payload: copy lk_s.elf to EFIESP as emmc_appsboot.mbn"
sha256sum "$DIR/lk_s.elf" "$DIR/emmc_appsboot.mbn" >&2
