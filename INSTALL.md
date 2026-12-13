# Installing Linux on the Microsoft Lumia 550

> [!WARNING]
> Experimental and **not validated on a physical Lumia 550 yet**. The userspace,
> the boot image and the bootloader install path are written, but there is
> still **no device tree for `microsoft-saimaa`**, so the kernel cannot come up
> on the phone. Keep a full backup of the phone and do not erase Windows.
> I'm not responsable for briked device.

Two things are installed separately:

1. **the microSD card**: the kernel + initramfs as `boot.img`, booted by LK,
2. **the bootloader on the phone** (once): BootShim + LK on the EFIESP
   partition, so that the Lumia UEFI runs LK instead of Windows.

---

## 0. Requirements

- Lumia 550 (`RM-1127` / `RM-1128`), bootloader **unlocked with WPInternals**
  (Windows only). The 550 is a "Spec B" device in WPInternals.
- A Windows PC for WPInternals (unlock + mass storage mode).
- A Linux PC with `mkbootimg`, `cpio`, `mke2fs`, `sfdisk`, `readelf`, `dd`.
- A microSD card (the default image is 256 MiB; use a 512 MiB card or more).
- `boot/BootShim.efi` from this repository (imbushuo/boot-shim
  `elf-loader-pre3`, SHA-256
  `21fc9efd2090ece34fe681a513cc87f3590265100412b214128b5a12b3cc4981`).

---

## 1. Build the bootloader (optional, binaries are in `boot/`)

`boot/lk_s.elf` is already built and linked at `0x8FC00000`. To rebuild it:

```sh
./boot/build-lk.sh
```

Why `0x8FC00000` instead of the stock msm8909 `0x8F600000`? On a Qualcomm
phone, SBL loads `aboot` at `0x8F600000`; on a Lumia, that slot holds the
Windows UEFI. BootShim runs *inside* that UEFI and copies LK to the address
the ELF asks for, so the port links it 6 MiB higher (same +6 MiB delta as the
Lumia 1520 port, `0x0F900000` -> `0x0FF00000`).

If BootShim prints `Fail: Invalid entry point` or `Failed to allocate memory
for ELF payload`, that address is taken on your firmware. Rebuild at another
1 MiB-aligned address below the `0x90100000` scratch area, for example:

```sh
MEMBASE=0x8fd00000 ./boot/build-lk.sh
# or the stock slot, if it happens to be free:
MEMBASE=0x8f600000 ./boot/build-lk.sh
```

`build-lk.sh` refuses to install an ELF that BootShim cannot load: the entry
point must match `MEMBASE`, the `LOAD` segment that starts there must be
identity-mapped with `p_filesz == p_memsz` (BootShim copies `p_memsz` bytes
from the file), and the SD-boot code (`fsboot_boot_first`) must be compiled in.

You then have:

| File | Use |
|---|---|
| `boot/lk_s.elf` | **the file to put on EFIESP**, renamed `emmc_appsboot.mbn` |
| `boot/emmc_appsboot.mbn` | same bytes, ready under the name BootShim looks for |
| `boot/lk`, `boot/lk.bin` | debug/flat builds, not used by BootShim |

---

## 2. Build `boot.img`

```sh
# with the device tree once you have it:
DTB=firmware/dts/qcom-msm8909-nokia-leo.dtb ./build-bootimg.sh

# or let it pick the first DTB it finds (currently a Nokia DTB: format test only)
./build-bootimg.sh
```

This produces `img-out/boot.img`: `zImage` with the DTB appended at the end,
the gzipped `rootfs/` as initramfs, and the addresses LK forces
(`kernel 0x80008000`, `ramdisk 0x82000000`, `tags 0x81E00000`).

`boot.img` uses the Android boot-image **format**, but the phone is not
Android: this is simply the container LK parses. BootShim never reads it; it
starts LK, and LK loads `boot.img` (from the ext2 card or from `fastboot`).

The same run also stages `img-out/efiesp/`, the two files that go on the
phone's EFIESP partition in step 4:

| File | Role on EFIESP |
|---|---|
| `resetphone.efi` | copy of `boot/BootShim.efi` |
| `emmc_appsboot.mbn` | copy of `boot/lk_s.elf`, under the name BootShim looks for |

Do **not** try to mount `boot.img`: it is an Android boot container, not a
filesystem. To inspect it:

```sh
./unpack-bootimg.sh img-out/boot.img
ls img-out/bootimg-unpacked/  # zImage, appended.dtb, ramdisk, rootfs/
```

---

## 3. Write the microSD card

```sh
SIZE_MB=512 ./make-sd-image.sh    # -> img-out/cheip-saimaa-sd.img
lsblk                             # find the card, e.g. /dev/sdb
sudo dd if=img-out/cheip-saimaa-sd.img of=/dev/sd(remplace by real sd card) bs=4M conv=fsync status=progress
sync
```

`/dev/sdb` must be **the card**, not your system disk: this erases it.

The image is an MBR disk with one **ext2** partition starting at 1 MiB and
`boot.img` at its root. That is exactly what LK looks for: `fs_boot.c` scans
SD partitions, only mounts ext2, and looks for a file named `boot.img` in the
partition root. FAT/ext4/extlinux are not supported by this bootloader.

Insert the card in the phone **before** powering it on.

---

## 4. Install BootShim + LK on the phone (one time)

The Lumia 550 has no Android `aboot` partition. Its chain is:

```
PBL -> SBL -> Qualcomm UEFI -> Windows Boot Manager
```

The port inserts itself where "Reset My Phone" is launched (volume-down at
boot):

```
UEFI -> resetphone.efi (= BootShim) -> emmc_appsboot.mbn (= LK) -> boot.img
```

### 4.1 Unlock and enter mass storage

1. On **Windows**, unlock the bootloader with
   [WPInternals](https://github.com/ReneLergner/WPinternals) (Spec B unlock).
2. Before anything else, make a **full eMMC backup** with WPInternals /
   Win32DiskImager and keep it somewhere safe. It contains the phone's
   calibration data and is needed to go back to Windows.
3. In WPInternals, choose **Switch to Mass Storage Mode**. The phone now
   exposes its GPT partitions over USB. If the phone reboots, put it back in
   mass storage mode with WPInternals.

### 4.2 Replace `resetphone.efi` and drop LK

The volume to modify is **EFIESP** (FAT). On Linux:

```sh
lsblk                              # the phone shows up as another disk
sudo mkdir -p /mnt/efiesp
sudo mount -t vfat /dev/sdX1 /mnt/efiesp     # EFIESP partition
```

Back up the original, then install the two files:

```sh
# save the original first
cp /mnt/efiesp/Windows/System32/boot/resetphone.efi ~/resetphone.efi.bak

# BootShim takes the place of resetphone.efi
sudo cp img-out/efiesp/resetphone.efi /mnt/efiesp/Windows/System32/boot/resetphone.efi

# LK must be at the root of the same volume, with exactly this name.
# BootShim checks that it is an ARM32 ELF, not the flat .mbn.
sudo cp img-out/efiesp/emmc_appsboot.mbn /mnt/efiesp/emmc_appsboot.mbn

sync
sudo umount /mnt/efiesp
```

Paths on EFIESP are case-insensitive. If the exact path differs on your
firmware, it is the one recorded in the Windows BCD entry "Reset My Phone
Application"; `dir /s resetphone.efi` in a Windows shell on that volume finds
it.

On Windows, the same operation is a copy/paste in Explorer (enable "file name
extensions" and keep the `.efi` / `.mbn` names).

> `img-out/efiesp/` is produced by `build-bootimg.sh`, which checks the ELF
> against BootShim's requirements before staging it. If you rebuilt LK, rerun
> the script first; `boot/emmc_appsboot.mbn` is the same bytes, but the staged
> file is what step 1 validated.

### 4.3 Boot LK

1. Insert the microSD with `boot.img`.
2. Power on while **holding volume-down**. The UEFI runs `resetphone.efi`
   instead of Windows: BootShim prints a few lines, copies LK, and jumps.
3. LK then exposes **fastboot over USB**. Check it:

   ```sh
   fastboot devices
   ```

   LK also scans the SD first on a normal boot (`fs_boot.c`): if the card has
   a valid ext2 `boot.img`, it boots it without going through fastboot.

If the screen stays black, LK may simply have no display driver for the 550;
`fastboot devices` is the real check.

---

## 5. Test a boot image without touching the card

Once LK is running:

```sh
fastboot boot img-out/boot.img     # loads it in RAM, no partition is written
```

This is also the only card-less path: EFIESP is FAT, `boot.img` must stay on
the ext2 microSD, and this LK has no FAT driver. If `fastboot boot` returns,
the phone reboots into whatever the eMMC holds (Windows or the SD card path).
It is the fastest way to iterate on the DTB.

---

## 6. Reaching the system

`rootfs/etc/init.d/rcS` loads `g_ether`, sets `usb0` to `172.16.42.1/24` and
starts `telnetd`:

```sh
sudo ip addr add 172.16.42.2/24 dev <usb-net-interface>
telnet 172.16.42.1
```

There is no password on this bring-up image. If `usb0` never appears, USB is
not described by the DTB; the remaining console is the UART (`ttyMSM0`,
115200n8, already on the kernel command line).

---

## 7. Going back to Windows

1. Put back the original `resetphone.efi`:

   ```sh
   cp ~/resetphone.efi.bak /mnt/efiesp/Windows/System32/boot/resetphone.efi
   rm -f /mnt/efiesp/emmc_appsboot.mbn
   sync
   ```

2. Or flash an official FFU with WPInternals in flash mode.
3. Restore the full eMMC backup if you also erased the Android/Linux
   partitions. The bootloader unlock is lost on any firmware flash; unlock
   again with WPInternals if needed.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `mount: unknown filesystem type` on `boot.img` | Normal. `boot.img` is an Android boot container, not a filesystem; use `unpack-bootimg.sh`. |
| Card partition mounts, `boot.img` is there, phone ignores it | Partition must be **ext2** (LK does not read FAT/ext4), and the file must be at its root. Repartition with `make-sd-image.sh`. |
| BootShim: `Fail: Invalid entry point` or `Failed to allocate memory for ELF payload` | LK's link address is occupied. Rebuild with `MEMBASE=...` (see step 1). |
| BootShim: `Cannot load this LK image` | The file on EFIESP is not an ARM32 **ELF**, or is truncated. Copy `boot/lk_s.elf` again as `emmc_appsboot.mbn`. |
| BootShim: `LOAD section size inconsistent` | The LK ELF merges `.bss` into the loaded segment (`p_filesz != p_memsz`). Rebuild with `./boot/build-lk.sh`; do not pad the file by hand. |
| No fastboot after volume-down | Wrong BCD action / wrong EFIESP path: the file must be exactly `resetphone.efi` where Windows expects it. Restore the backup and retry. |
| LK starts but `Unable to load boot.img from ext2` | No ext2 partition with `boot.img` on the SD, or the card is not detected. |
| Kernel resets/panics immediately | Wrong or missing DTB; check the DTB and the `console=`/`rdinit=` command line in `boot-info.txt`. |
| No display / no UART | Panel and UART are described by the DTB; without a `microsoft-saimaa` DTB they do not exist. |

---

## What is still missing

The actual blocker is the **device tree**: there is no
`qcom-msm8909-microsoft-saimaa.dts` in the 6.1 tree (only Nokia Leo and
Sparkler). Memory, regulators, UART, USB, eMMC/SD and the panel must be
described for the kernel to boot and for USB networking to work. See
`README.md`, `STRUCTURE.md` and the porting notes. Until that DTB exists,
the boot chain above can be installed and will stop at the kernel.
