# Installing Linux on the Microsoft Lumia 550

> [!WARNING]
> Experimental. The **BootShim + LK chain is validated on a physical Lumia
> 550**: BootShim runs from the BCD reset entry, the UEFI splash/BootShim log
> stays visible while LK runs, and LK exposes fastboot over USB. **The kernel
> boots fully to userspace, the panel display/console stays up, and the USB
> gadget + telnet shell work**: `fastboot boot img-out/boot.img` reaches the
> BusyBox `/init`, runs `rcS`, `g_ether` (RNDIS) binds and the phone enumerates
> as `0525:a4a2 Netchip Linux-USB Ethernet/RNDIS Gadget`; `telnet
> 172.16.42.1` gives a root shell (`telnetd` runs `/bin/sh` directly; the root
> account password is `root` in `/etc/shadow`). The framebuffer relocation and
> display are validated on hardware: LK moves the live UEFI scan-out from
> `0x80400000` to `0x83200000`, and the DTB makes the `simple-framebuffer`
> device claim the MDSS clocks and `MDSS_GDSC`, so `simpledrm`/`fbcon` keep the
> bootloader's scan-out alive and the console stays visible after the kernel
> log lines. Re-copy the rebuilt `emmc_appsboot.mbn` (470,792 bytes / `0x72F08`)
> to EFIESP. Keep a full backup of the phone and do not erase Windows. I'm not
> responsible for bricked devices.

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

`boot/lk_s.elf` is already built (470,792 bytes / `0x72F08`, SHA-256
`19ccb7eebc5338e73f95f7fb4721ab6640b4c404cbb2186595309996dad76201`) and
linked at `0x8FC00000`. To rebuild it:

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
# automatically picks firmware/dts/qcom-msm8909-msft-lumia-saimaa.dtb
./build-bootimg.sh

# or force a DTB explicitly:
DTB=firmware/dts/qcom-msm8909-msft-lumia-saimaa.dtb ./build-bootimg.sh
```

This produces `img-out/boot.img`: `zImage` with the DTB appended at the end,
the gzipped `rootfs/` as initramfs, and the addresses LK forces
(`kernel 0x80008000`, `ramdisk 0x82000000`, `tags 0x81E00000`). `boot.img` is
the canonical name for every test image; do not rename it, because LK looks
for that exact name. The current image is 15,613,952 bytes (SHA-256
`938ffeb0044e8e3fde384ce35fdfd606915a8d8fd21334ebd32ea3c7420ee3b5`), using
`kernel/zImage` (5,874,176 bytes, SHA-256
`0f10cf1dc7ce3f105d50d306dba3ab84eba8cf75271063ad81096454e984e639`, kernel
version `6.1.0-saimaa`) and the main `no-map` DTB (SHA-256
`2462538d3caea41f26f922da6ede49d07b32564533a42bbd9be88b7dd4605c9e`).
`rootfs/boot/zImage`, `rootfs/boot/dtbs/` and `rootfs/boot/lk/` are kept in
sync with `kernel/zImage`, `firmware/dts/` and `boot/`, and
`kernel/config-microsoft-saimaa.armv7` matches the kernel build `.config`.

> Build note (vermagic): the kernel version must match the rootfs modules'
> vermagic. `scripts/setlocalversion` appends a `+` when HEAD is not on an
> exact git tag; the kernel tree is anchored with an annotated tag
> (`saimaa-base`) to keep a clean `6.1.0-saimaa`. Otherwise every `modprobe`
> fails and the USB gadget never enumerates.

> Build note (display clocks): the `simple-framebuffer` node must list the
> seven MDSS clocks (`GCC_MDSS_AHB_CLK`, `GCC_MDSS_AXI_CLK`,
> `GCC_MDSS_BYTE0_CLK`, `GCC_MDSS_ESC0_CLK`, `GCC_MDSS_MDP_CLK`,
> `GCC_MDSS_PCLK0_CLK`, `GCC_MDSS_VSYNC_CLK`) and
> `power-domains = <&gcc MDSS_GDSC>`. Without them, Linux's
> `clk_disable_unused()` and `genpd_power_off_unused()` shut the display
> controller down at late init and the panel goes gray/black right after the
> kernel log lines.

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

The port chain-loads LK from a Windows Boot Manager application:

```
UEFI -> resetphone.efi / BootShim.efi (= BootShim) -> emmc_appsboot.mbn (= LK) -> boot.img
```

A **normal** power-on still boots Windows. Replacing `resetphone.efi` alone
does nothing: that file is only run if the BCD selects it. The entry must be
declared and selected in the BCD (4.3), and BootShim is test-signed, so the
entry must also skip integrity checks.

On a **desktop Windows 10** install (as opposed to Windows 10 Mobile), the
installer usually rebuilds the BCD and drops the `Reset Phone Application`
entry and the volume-down mapping. In that case the file you replaced is
never launched, and the phone boots Windows as before. Use Option B in 4.3.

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
firmware (some builds use `resetmyphoneapp.efi`), it is the one recorded in the
BCD entry that volume-down launches; `dir /s *.efi` in a Windows shell on that
volume shows the real names. If there is no such file (typical after a desktop
Windows 10 install), skip this step and use Option B in 4.3: you only need
BootShim on the ESP and `emmc_appsboot.mbn` at the root of EFIESP.

On Windows, the same operation is a copy/paste in Explorer (enable "file name
extensions" and keep the `.efi` / `.mbn` names).

> `img-out/efiesp/` is produced by `build-bootimg.sh`, which checks the ELF
> against BootShim's requirements before staging it. If you rebuilt LK, rerun
> the script first; `boot/emmc_appsboot.mbn` is the same bytes, but the staged
> file is what step 1 validated.

### 4.3 Declare BootShim in the BCD (required)

Do this from the Windows PC while the phone is in mass storage mode. The BCD
is `\EFI\Microsoft\Boot\BCD` on the EFIESP volume; call its drive letter `E:` or `D:`
below (assign one in Disk Management if needed). Back it up first:

```bat
cd /d D:\EFIESP\EFI\Microsoft\BOOT
copy BCD BCD.bak
bcdedit /store BCD /enum ALL
```

Check that this is the BCD the phone actually boots: it should list the
Windows entry the phone uses. If the phone has a separate ESP (desktop Windows
installs often do), edit the BCD on **that** volume and put BootShim there.

#### Option A - reuse the Reset Phone entry

Only works if `enum ALL` lists a `Reset Phone Application` entry (or an entry
whose path is `\Windows\System32\Boot\resetphone.efi`). Note its GUID, then:

```bat
set RP={guid-of-reset-phone-entry}
bcdedit /store BCD /set %RP% path \Windows\System32\Boot\resetphone.efi
bcdedit /store BCD /set %RP% device partition=E:
bcdedit /store BCD /set %RP% nointegritychecks yes
bcdedit /store BCD /set %RP% testsigning yes
bcdedit /store BCD /set {bootmgr} nointegritychecks yes
bcdedit /store BCD /set {bootmgr} testsigning yes
```

`device partition=` must be the **EFIESP partition itself**, not the Windows
volume. On Windows 10 Mobile, EFIESP is often mounted as a folder
`D:\EFIESP` inside the Windows volume (`D:`); the `{default}` entry also uses
`partition=D:`. Setting the reset entry to `partition=D:` makes it load
`D:\Windows\System32\Boot\resetphone.efi` from the Windows partition instead of
the EFIESP file, fail, and fall back to Windows. Use the same `device` shown
for `{bootmgr}` (e.g. `\Device\HarddiskVolume37`), or assign a drive letter to
the EFIESP partition in Disk Management and use that letter:

```bat
bcdedit /store BCD /enum ALL
bcdedit /store BCD /set %RP% device partition=\Device\HarddiskVolumeXX
```

Make sure the path above is the file you actually replaced: some firmwares
use `resetphone.efi`, others `resetmyphoneapp.efi`. If the entry exists but
the volume-down key is not mapped to it, map it (volume-down is
`custom:54000002`, volume-up is `custom:54000001`):

```bat
bcdedit /store BCD /set {bootmgr} custom:54000002 %RP%
```

#### Option B - dedicated BootShim entry (recommended on desktop Windows)

This does not depend on `resetphone.efi` at all. Put BootShim on the same
partition as the BCD and create a boot application entry:

```bat
:: copy BootShim.efi from the repo to the ESP, e.g. E:\EFI\Boot\BootShim.efi
copy C:\path\to\BootShim.efi E:\EFI\Boot\BootShim.efi

bcdedit /store BCD /create /application bootapp /d "Linux (BootShim)"
:: use the {guid} printed by the command above
bcdedit /store BCD /set {guid} path \EFI\Boot\BootShim.efi
bcdedit /store BCD /set {guid} device partition=E:
bcdedit /store BCD /set {guid} inherit {bootloadersettings}
bcdedit /store BCD /set {guid} nointegritychecks yes
bcdedit /store BCD /set {guid} testsigning yes
bcdedit /store BCD /set {bootmgr} nointegritychecks yes
bcdedit /store BCD /set {bootmgr} testsigning yes
```

`emmc_appsboot.mbn` still goes at the root of a FAT volume (EFIESP is fine):
BootShim opens that exact file name at the root of every filesystem it can
see and uses the first one found.

Select the entry with one of:

```bat
:: visible Windows boot menu; volume keys select, power validates
bcdedit /store BCD /set {bootmgr} displaybootmenu yes
bcdedit /store BCD /set {bootmgr} timeout 5
bcdedit /store BCD /displayorder {guid} /addlast

:: or volume-down at power-on, like the stock reset entry
bcdedit /store BCD /set {bootmgr} custom:54000002 {guid}

```

> Avoid `bootsequence` for the first test. On Lumia firmware it behaves as a
> **persistent** value, not a one-shot: if BootShim fails, bootmgr shows its
> blue error screen and reboots into the same entry forever. Prefer
> `custom:54000002` (volume-down) or `displaybootmenu`, so a normal power-on
> still reaches Windows. If you already set `bootsequence`, clear it with
> `bcdedit /store BCD /deletevalue {bootmgr} bootsequence`.

With Option B you can restore the original `resetphone.efi` if you already
replaced it.

> A broken BCD can stop the phone from reaching mass storage mode again. Keep
> `BCD.bak` and the full eMMC backup from 4.1.

### 4.4 Boot LK

1. Insert the microSD with `boot.img`.
2. Power on and select the BootShim entry (volume-down or boot menu, per
   4.3). For volume-down on a Lumia: hold **volume-down before** pressing
   power, keep holding it when the phone vibrates (release power, not
   volume-down). BootShim prints a few lines, copies LK, and jumps. On the
   phone the UEFI console is not visible, so a black/blank screen after the
   splash does not mean it failed — and a blue error screen with no text is
   bootmgr reporting a BootShim error.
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

Expected on the current hardware test: the boot splash stays visible, coloured
diagnostic stripes appear, then kernel log lines are drawn through
`simpledrm`/`fbcon`, and the panel stays on the console (the MDSS clocks and
`MDSS_GDSC` are kept enabled by the simple-framebuffer device). The phone
enumerates on USB as a RNDIS gadget (`0525:a4a2 Netchip Linux-USB
Ethernet/RNDIS Gadget`) and `telnet 172.16.42.1` gives a root shell.

---

## 6. Reaching the system

`rootfs/etc/init.d/rcS` loads `g_ether`, sets `usb0` to `172.16.42.1/24` and
starts `telnetd`. **Validated on hardware**: the phone enumerates as a RNDIS
gadget and a root shell is reachable.

```sh
# host side: find the usb interface (e.g. enp0s20f0u3, usb0)
ip a
sudo ip addr add 172.16.42.2/24 dev <usb-net-interface>
telnet 172.16.42.1        # direct root shell (telnetd -l /bin/sh)
```

`rcS` starts `telnetd -l /bin/sh`, so the shell is already root (no login
prompt). The root account password is `root` (set in `rootfs/etc/shadow`) for
programs that use `login`. `lsusb` must list
`0525:a4a2 Netchip Linux-USB Ethernet/RNDIS Gadget`. The panel display stays on
the console at the same time. The remaining console is the UART (`ttyMSM0`,
115200n8, already on the kernel command line), not wired to a physical
connector yet.

---

## 7. Going back to Windows

1. Put back the original `resetphone.efi`:

   ```sh
   cp ~/resetphone.efi.bak /mnt/efiesp/Windows/System32/boot/resetphone.efi
   rm -f /mnt/efiesp/emmc_appsboot.mbn
   sync
   ```

2. If the phone no longer reaches Windows (broken BCD, BootShim error loop),
   WPInternals can still enter **mass storage mode at the SBL level** on an
   unlocked Spec B phone. Mount EFIESP `\EFI\Microsoft\Boot`, put back
   `BCD.bak` over `BCD`, clear `bootsequence` if needed:

   ```bat
   bcdedit /store BCD /deletevalue {bootmgr} bootsequence
   ```

3. Or flash an official FFU with WPInternals in flash mode.
4. Restore the full eMMC backup if you also erased the Android/Linux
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
| Files replaced, but the phone still boots Windows | The BCD never launches BootShim. Replacing `resetphone.efi` only matters if the selected entry points to it; on desktop Windows 10 the Reset Phone entry and volume-down mapping are usually gone. Enumerate the BCD (`bcdedit /store BCD /enum ALL`) and add a dedicated BootShim entry (4.3, Option B). |
| Volume-down at boot always boots Windows, no "!" / reset screen | First check the volume-down key works normally in Windows (volume slider). Then restore the stock `resetphone.efi` and retry: if the stock reset screen still does not appear, the boot firmware/BCD is not invoking the reset entry (check `custom:54000002` on `{bootmgr}` and that the entry `path` matches the real file, `resetphone.efi` or `resetmyphoneapp.efi`). If the stock screen appears, the key and BCD are fine and BootShim is being rejected or failing: re-check `testsigning`/`nointegritychecks` on the entry and `{bootmgr}`, secure boot state in WPInternals, and the LK link address (step 1). |
| Reset app worked before, but with BootShim volume-down just reaches Windows | BootShim is skipped or fails and bootmgr falls back to the default Windows entry. If the boot takes about 5 s longer than normal (BootShim's built-in error delay), BootShim ran and failed: check `emmc_appsboot.mbn` (ELF, same bytes as current `boot/lk_s.elf`, EFIESP root, only copy) then retry another `MEMBASE`. If there is no delay, bootmgr never loaded it: `testsigning`/`nointegritychecks` missing on the reset entry or `{bootmgr}`, secure boot still on, or wrong `path`/`device partition=` in BCD. |
| Entry selected but Windows still starts | BootShim is test-signed: check `testsigning yes` and `nointegritychecks yes` on the entry and on `{bootmgr}` (4.3). |
| Blue error screen / reboot loop right after selecting BootShim | Bootmgr ran BootShim, BootShim returned an error, and bootmgr displayed its error screen. A persistent `bootsequence` then loops. Restore `BCD.bak` from WPInternals mass storage mode, clear `bootsequence`, and check: `emmc_appsboot.mbn` is the current LK ELF at the root of EFIESP (470,792 bytes, SHA-256 `19ccb7ee...`), no other volume has a stray `emmc_appsboot.mbn`, and the link address is free (rebuild with another `MEMBASE`, see step 1). Use `custom:54000002` instead of `bootsequence` for the retry. |
| No fastboot after selecting BootShim | Check `emmc_appsboot.mbn` is an ELF at the root of a FAT volume (EFIESP), and that the entry's `path`/`device partition=` point to the BootShim file. If the UEFI prints an error, it may be invisible on the phone; LK should still enumerate as fastboot. |
| LK starts but `Unable to load boot.img from ext2` | No ext2 partition with `boot.img` on the SD, or the card is not detected. |
| BootShim log shows `Payload image size: 0x...` not matching the local LK | BootShim loaded a different LK. The current `boot/lk_s.elf` is 470,792 bytes = `0x72F08` (SHA-256 `19ccb7ee...`). BootShim scans **all** SimpleFileSystem volumes and loads the first `emmc_appsboot.mbn` it finds: replace the copy on EFIESP with `img-out/efiesp/emmc_appsboot.mbn` (or `img-out/EFIESP.new.img`) and remove any stray old copy on other FAT volumes. |
| BootShim log shows `Jump to address 0x000C7E...` instead of `0x8FC00000` | Harmless BootShim printf bug (`%x` on a 64-bit variable). The actual allocation is the `Allocate memory at 0x8FC00000` line; the jump target is still `0x8FC00000`. |
| Kernel resets/panics immediately | Wrong or missing DTB; check the DTB and the `console=`/`rdinit=` command line in `boot-info.txt`. |
| No display / no UART | The panel and MDSS are alive: the UEFI splash/BootShim log stays visible while LK runs, and `fastboot oem mdpstat` confirmed the UEFI scan-out is `MDP_DMA_P_BUF_ADDR=0x80400000`, 720x1280, stride 2880 (`config=0x0418213f`), not the DTB's `0x83200000`. The current LK copies that buffer to `0x83200000` and repoints the register before loading the kernel (validated on hardware); diagnostic stripes written at `0x83200000`, kernel log lines and the console through `simpledrm`/`fbcon` now appear and stay on the panel. UART1 (`ttyMSM0`) is still unvalidated; the display is kept alive from LK's panel/DSI setup, with no native MDSS/DSI panel driver yet. |
| BootShim log lines appear, then the screen goes black, but `fastboot devices` lists the phone | Hardware-validated cause: with an empty panel name, `oem_panel_select()` falls back to a hw-id default (e.g. HX8394D 720p) and `target_display_init()` from `aboot_init()` reprogrammed MDSS for a panel the Lumia does not have, blanking the UEFI splash at handoff. Fixed in `aboot.c`: display init is skipped unless a panel name is explicitly given; manual probing remains via `fastboot oem disp-on`. Re-copy the current LK to EFIESP if this still happens. |
| `fastboot oem ...` answers `(bootloader) unknown command` | The LK on EFIESP predates the diag commands (`oem mdpstat`, `oem movefb`, ...). Compare the BootShim log's `Payload image size:` (hex) with `stat -c %s boot/lk_s.elf` (decimal), re-copy `img-out/efiesp/emmc_appsboot.mbn` (or `img-out/EFIESP.new.img`) to the root of every FAT volume, and remove any stray older copies. |
| After a real `fastboot boot` the panel shows coloured stripes, then kernel log lines, then the console stays on screen; `lsusb` shows a RNDIS gadget and telnet works | This is the current expected behaviour. The panel used to go gray after the kernel logs because `clk_disable_unused()` and `genpd_power_off_unused()` turned off the MDSS clocks and `MDSS_GDSC` at late init; fixed by listing the seven MDSS clocks and `power-domains = <&gcc MDSS_GDSC>` on the `simple-framebuffer` node. Rebuild `boot.img` if an old DTB is in use. A black screen + missing USB was the earlier kernel/module vermagic mismatch (`6.1.0-saimaa+` vs `6.1.0-saimaa`), fixed by the annotated tag `saimaa-base`. |
| After a real `fastboot boot` the screen stays black, the phone vanishes from USB, then re-enumerates by itself ~30 s later | The kernel was entered and died early: silent panic (`panic=10` reboot) or watchdog reset. A persistent `{bootmgr} bootsequence` pointing at the BootShim entry brings the phone back to LK automatically. Watch `sudo dmesg -w`: repeating `USB disconnect -> Lumia BootMgr -> 18d1:d00d` cycles confirm a reboot loop; a single transition followed by permanent silence indicates a hard hang instead. |

### Diagnosing a silent boot (LK diag runbook)

The LK in `boot/msm8909-lk2nd` carries diagnostic fastboot OEM commands (see the
diag commit recorded in this repo). On a freshly started LK, `dryboot` defaults
to 0; the flag resets whenever LK restarts.

0. `fastboot oem mdpstat` - dumps the live MDP/MDSS scan-out registers:
   `DMA_P_BUF_ADDR` (`REG_MDP(0x90008)`), `DMA_P_SIZE`
   (height<<16 | width), `DMA_P_BUF_Y_STRIDE`, `DMA_P_CONFIG`, DSI enable and
   timing, and the RGB1 overlay path. Observed on hardware: `intf_sel=0x00000840`,
   `dma_p config=0x0418213f`, `fb base=0x80400000 720x1280 stride=2880`,
   `dsi en=0x00000000`, RGB1 empty. The same command now also prints
   `dma_kick=REG_MDP(0x0c)` (the real `MDP_DMA_P_START`/kick register; the old
   `dma_start` at `0x44` was a wrong offset).
1. `fastboot oem fbstat [addr]` - nonzero census of the framebuffer at `addr`
   (default `0x83200000`). On real hardware this reported `nonzero=3358` of
   921600 pixels: the region is essentially empty, so the DTB's assumption
   that UEFI scans out from `0x83200000` is **wrong for this phone**. The
   live splash buffer lives somewhere else in DRAM.
2. `fastboot oem fillfb [color] [addr] [bytes]` - paint candidate memory
   magenta (defaults preserved for the old behaviour). Painting `0x83200000`
   changed nothing on screen before the scan-out was repointed, confirming
   step 1: wrong address, not a dead panel. Use this to eyeball-test
   addresses found by step 3a.
   `fastboot oem movefb [dst] [bytes] [kick]` - copies the current
   `MDP_DMA_P_BUF_ADDR` buffer to `dst` (default `0x83200000`, `0x384000`
   bytes) and repoints the register; `kick` non-zero also writes
   `REG_MDP(0x0c)=1` (`MDP_DMA_P_START`) to test whether the active DMA needs
   a kick to latch the new base. The current LK runs this relocation
   automatically before `memmove()`-ing the kernel/ramdisk in `cmd_boot`,
   `boot_linux_from_mmc` and `boot_linux_from_flash`.
3. Finding the real framebuffer:
   a. `fastboot oem scanfb <startHex> <endHex> [minrun]` - walks DRAM word by
      word and reports every run of >= `minrun` (default 64 = 256 same-color
      pixels) identical nonzero words: the solid logo squares of the frozen
      UEFI splash are exactly such runs, ordinary RAM almost never is. Scan
      e.g. `oem scanfb 0x80000000 0xa0000000` then `... 0xa0000000
      0xc0000000` (max 512 MiB per call; progress heartbeat every 1 MiB).
      Cross-check candidates with `fbstat <addr>` (a live splash shows dense
      content there), then confirm visually with `fillfb <color> <addr>`.
   b. Once an address is proven, the DTS's `simple-framebuffer` at
      `0x83200000` can be used as a relocation target. The current LK copies
      the live `MDP_DMA_P_BUF_ADDR` buffer there and repoints the register
      (`diag_fb_preserve()`, called before the kernel/ramdisk `memmove` in
      `cmd_boot`, `boot_linux_from_mmc` and `boot_linux_from_flash`);
      simpledrm/fbcon then own the same buffer MDSS keeps scanning, so the
      console appears on the frozen-screen session.
4. `fastboot oem disp-on` - runs `target_display_init()` and reports the
   selected panel name; an empty or unknown panel means this LK has no panel
   driver for the 550, as expected.
5. `fastboot oem dryboot 1` + `fastboot boot img-out/boot.img` - LK prepares the
   final DTB/cmdline but does **not** jump into the kernel;
   `fastboot get_staged final.dtb` then retrieves the exact DTB for offline
   inspection (`dtc -I dtb -O dts`). `fastboot oem dryboot 0` resumes real
   boots. Every boot made while dry-run is active prints `DIAG: dry-run boot
   prep start`; if that line appears, the kernel was never entered.
6. `fastboot oem keepdisp 1` before a real boot keeps LK from calling
   `target_display_shutdown()` - test this to see whether the blank-out at the
   handoff comes from LK itself.

Display console facts for the current kernel (ermproject `msm8909-linux`,
6.1-based): `CONFIG_SYSFB_SIMPLEFB` cannot be enabled on ARM (it depends on
`X86 || EFI`), but it is not needed. This tree's `drivers/of/platform.c`
explicitly creates a platform device from the `simple-framebuffer` node under
`/chosen`, the built-in `simpledrm` binds it (`CONFIG_DRM_SIMPLEDRM=y`),
`CONFIG_DRM_FBDEV_EMULATION=y` provides the fbdev, and `fbcon` takes over
`console=tty0`. Once the kernel reaches its initcalls this gives a full
software console path, and hardware confirms `simpledrm` + `fbcon` draw
kernel log lines on the panel with the main `no-map` DTB. The kernel boots
fully to userspace and the USB gadget (RNDIS) + telnet shell work. The display
stays alive because the `simple-framebuffer` node claims the MDSS clocks and
`MDSS_GDSC`: Linux's `clk_disable_unused()` and `genpd_power_off_unused()` no
longer power the display controller down at late init. This keeps LK's
panel/DSI setup running; Linux still has no mainline MDSS/DSI panel driver for
the Lumia 550. UART1 is still unvalidated on a physical connector.

---

## What is still missing

The boot chain is validated on hardware up to a working Linux userspace:
BootShim prints its log, starts LK, the UEFI splash stays visible and
`fastboot devices` lists the phone. `fastboot boot img-out/boot.img` boots the
kernel fully to userspace — BusyBox `/init`, `rcS` — and the USB gadget (RNDIS,
`g_ether`) enumerates as `0525:a4a2 Netchip Linux-USB Ethernet/RNDIS Gadget`;
`telnet 172.16.42.1` gives a direct root shell (`telnetd -l /bin/sh`; root
password is `root` in `/etc/shadow`). The framebuffer relocation (LK copies
the UEFI scan-out from `0x80400000` to the DTB-reserved `0x83200000`), the
`simpledrm`/`fbcon` console (diagnostic stripes + kernel log lines) and the
panel staying alive after boot are validated on hardware: the
`simple-framebuffer` node claims the MDSS clocks and `MDSS_GDSC` so
`clk_disable_unused()` and `genpd_power_off_unused()` do not shut the display
controller down.

A minimal `qcom-msm8909-msft-lumia-saimaa.dts` is included (`firmware/dts/`):
it reuses the mainline 6.1 MSM8909/PM8909 platform description and declares the
simple framebuffer at `0x83200000` (with the MDSS clocks and `MDSS_GDSC`),
eMMC/SD, USB peripheral (`dr_mode = "peripheral"`) with PM8909 VBUS detection,
RPM regulators and UART1. The kernel version is pinned to a clean
`6.1.0-saimaa` (annotated tag `saimaa-base`) so it matches the rootfs modules'
vermagic — without that, every `modprobe` fails and the USB gadget does not
enumerate.

What is still missing for a usable port:

- **Native display driver**: the display still uses the scan-out and panel/DSI
  init performed by LK/UEFI, kept alive by `simpledrm`; a mainline MDSS/DSI
  panel driver for the Lumia 550 is not written yet.
- The Lumia 550 panel/touchscreen controller, Wi-Fi/Bluetooth firmware and
  calibration, modem, audio, sensors and exact regulator constraints.
- systemd is not used: the rootfs is a minimal BusyBox + `bash` initramfs
  (`bash` and its musl/readline/ncurses libraries are bundled so bash scripts
  such as `neofetch` run). A full
  systemd rootfs would require a real filesystem on eMMC/SD (a possible later
  step).

The LK side now also accepts mainline `/memory@...` nodes; copy the rebuilt
`emmc_appsboot.mbn` to EFIESP or LK will stop before starting the kernel.
