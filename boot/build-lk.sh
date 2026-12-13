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
# Keep the normal linker layout: one LOAD for .text/.rodata/.data (p_filesz ==
# p_memsz) and a separate, empty LOAD for .bss. BootShim only accepts the LOAD
# whose p_paddr is the entry point, and it copies p_memsz bytes from the file;
# merging .bss into that LOAD would make it read past the end of the ELF file.
log "building lk for msm8909 at $MEMBASE_HEX"
# Build out of tree: a previous build with other LDFLAGS (or another MEMBASE)
# leaves a generated linker script and objects behind, and make would reuse
# them. BOOTLOADER_OUT is what the LK makefile expects for this.
BOOTLOADER_OUT="$WORK/out"
make -C "$SRC" \
	TOOLCHAIN_PREFIX="$WORK/toolchain/arm-none-eabi-" \
	BOOTLOADER_OUT="$BOOTLOADER_OUT" \
	MEMBASE="$MEMBASE_HEX" \
	LDFLAGS="-gc-sections" \
	msm8909 >&2

OUT="$BOOTLOADER_OUT/build-msm8909"
[ -f "$OUT/lk_s.elf" ] || die "build produced no lk_s.elf"

# --- checks BootShim cares about -------------------------------------------
ENTRY="$(readelf -h "$OUT/lk_s.elf" | awk '/Entry point address:/ { print $NF }')"
[ "$ENTRY" = "$MEMBASE_HEX" ] || die "lk_s.elf entry is $ENTRY, expected $MEMBASE_HEX"
readelf -lW "$OUT/lk_s.elf" | awk -v entry="$ENTRY" '
	/^  LOAD/ {
		n++
		if ($3 != $4) {
			printf "LOAD %d: VirtAddr %s != PhysAddr %s\n", n, $3, $4
			bad = 1
		}
		if ($3 == entry) {
			entry_loads++
			if ($5 != $6) {
				printf "LOAD %d: FileSiz %s != MemSiz %s\n", n, $5, $6
				bad = 1
			}
			if ($5 == 0 || $2 == 0) {
				printf "LOAD %d: empty or starts at file offset 0\n", n
				bad = 1
			}
		}
	}
	END {
		if (n < 1) {
			print "no LOAD segment"
			bad = 1
		}
		if (entry_loads != 1) {
			printf "%d LOAD segments start at the entry point (expected 1)\n", entry_loads
			bad = 1
		}
		exit bad
	}' || die "lk_s.elf does not match BootShim's ELF requirements"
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
