# Installing Linux on the Microsoft Lumia 550

> [!WARNING]
> **Unofficial project — not affiliated with, endorsed by, or supported by
> Microsoft.** Installing this modifies the phone's boot chain (EFIESP) and
> writes a full SD card image: a failed flash, a wrong file or a power loss can
> **brick the device**. Back up your phone and the full eMMC first, keep the
> stock files, and do not erase Windows without a backup. I'm not responsible
> for bricked or damaged devices.

**Status — validated on a physical Lumia 550:** the BootShim + LK chain, the
kernel booting fully to userspace, the panel display/console, **booting from
the microSD card** (both rootfs variants), the first-boot `growroot` expansion
of `/` to the whole card, the RNDIS USB gadget and the telnet login
(`root`/`user`, password `root`). The card-less ramdisk path (`fastboot boot
img-out/boot.img`) is validated too.

**Wi-Fi (validated on hardware):** the Lumia 550 uses a Qualcomm WCN3610
2.4 GHz WLAN/BT combo on the WCNSS/pronto subsystem. The kernel carries
backported WCN3610 support (wcn36xx + qcom_wcnss_iris), the DTB enables the
WCNSS subsystem with iris compatible `qcom,wcn3610`, and `rcS` loads `rpmpd`,
`qcom_wcnss_pil` and `wcn36xx`. The rootfs ships the phone's own WCNSS
firmware as `lib/firmware/wcnss.mdt` — extracted from the stock Windows image
(the `qcwcnss8909.mbn` of the `MMO.QCWCNSS` package on the phone's SSD, which
is NTFS-compressed; the Lumia's TrustZone only accepts firmware it trusts, so
the community WCN3620 set was rejected with `-5`). Validated on hardware:
association with a WPA2-PSK network, a DHCP lease and internet access
(`ping 8.8.8.8`). The chip is 2.4 GHz only — a 5 GHz-only SSID is invisible
to it. Wi-Fi auto-connects at boot when `/etc/wpa_supplicant.conf` exists
(`rcS` runs `/usr/local/bin/wifi-start`, which starts `wpa_supplicant` +
`udhcpc` and retries until the network is up). Create that file once with:

```sh
printf 'ctrl_interface=/var/run/wpa_supplicant\nupdate_config=1\nnetwork={\nssid="SSID"\npsk="PASSPHRASE"\n}\n' > /etc/wpa_supplicant.conf
```

Then reboot, or apply it right away with `/usr/local/bin/wifi-start`.
The firmware also requires an NV image at init: `wcnss_ctrl` downloads
`lib/firmware/wlan/prima/WCNSS_qcom_wlan_nv.bin` to the coprocessor, and
without it the coprocessor aborts with a watchdog timeout before Wi-Fi comes
up. The rootfs therefore also ships a generic prima NV set (with
`WCNSS_qcom_cfg.ini`); the phone's own calibration data was not extracted
and the generic set works (association + internet validated on hardware).

**TLS and clock:** the phone has no working RTC here, so every boot starts
at 1970 and TLS then fails with "server certificate not trusted" (all
certificates look "not yet valid"). Both rootfs therefore ship the Alpine
CA store (`ca-certificates`: Mozilla bundle, hashed `/etc/ssl/certs`,
`c_rehash`/`update-ca-certificates`) and `/usr/local/bin/time-sync`,
started from `rcS`, which steps the clock from `pool.ntp.org` once the
network is up. `apk update`/`apk add` then work over HTTPS out of the box.

**Touchscreen (validated on hardware):** the Lumia 550's touch controller is
a Synaptics RMI4 device (product PLG0490-01) — identified from the Windows
ACPI tables (device `TSC1`, `_HID MSHW1003`): I2C5 (`blsp_i2c5`, 400 kHz) at
address 0x4B, interrupt on TLMM gpio13 (edge, active low). The DTB enables
`blsp_i2c5` with a `syna,rmi4-i2c` child (functions f01/f12); the in-kernel
rmi4 stack (`rmi_core`/`rmi_i2c` modules, loaded from `rcS`) registers a
multitouch `input0` device. Validated end-to-end in X: the xfce4 desktop
reacts to touches (`xinput list` shows "Synaptics PLG0490-01").

**X/touch (udev):** Xorg relies on udev to enumerate input devices, and
uevents are multicast — `input0` registers before `udevd` starts, so
`rcS` cold-plugs it (`udevadm trigger --action=add` + `settle`) after
starting `udevd --daemon`; the alpine rootfs ships eudev for this. Start X
only after boot has settled (the device tagged); if X was started earlier
it will not see the touchscreen until restarted. If you install X
manually (`apk add xfce4`), make sure `udevd` is running
(`apk add udev` if it is missing).

**Stock Windows SSD (NTFS):** the phone's Windows partition (`mmcblk0p32`)
is NTFS with LZX/XPRESS-compressed files. The `ntfs3` module (with
`CONFIG_NTFS3_LZX_XPRESS`) is included in both rootfs:
`modprobe ntfs3; mount -t ntfs3 -o ro /dev/mmcblk0p32 /mnt`.

Two things are installed, in this order:

1. **the bootloader on the phone** — one time (section 2): BootShim + LK on
   the EFIESP partition, declared in the Windows BCD. A normal power-on still
   boots Windows; the BootShim entry (volume-down) launches LK instead.
2. **the microSD card** — section 3: a two-partition MBR installation built by
   `./build-img.sh`. p1 `/boot` (ext2) holds the rootfs-mode `boot.img`; p2 `/`
   (ext4) holds the root filesystem. On first boot the rootfs expands to fill
   the whole card.

Boot chain:

```
PBL -> SBL -> Qualcomm UEFI -> Windows Boot Manager (BCD)
                                   |  volume-down (BootShim entry)
                                   v
                    resetphone.efi (= BootShim, EFI app)
                                   v
                    emmc_appsboot.mbn (= LK, ARM32 ELF)
                                   v
                    boot.img on the microSD (p1, ext2)  ->  Linux
```

Without the BootShim entry the phone boots Windows. With the entry but no
bootable card, LK falls back to fastboot over USB.

---

## 1. What you need

- Lumia 550 (`RM-1127` / `RM-1128`), bootloader **unlocked with WPInternals**
  (the 550 is a "Spec B" device).
- A Windows PC with [WPInternals](https://github.com/ReneLergner/WPinternals)
  (unlock, mass storage mode, BCD editing).
- A Linux PC with `mkbootimg`, `cpio`, `python3`, `readelf`, `dd`, e2fsprogs
  (`mke2fs`, `e2fsck`, `debugfs`), `sfdisk` and `fakeroot`.
- A microSD card of at least 256 MiB (the [nuxel](https://github.com/illdynamics/nuxel) variant needs at least a
  1 GiB card) + a card reader (any larger card works:
  the first boot expands `/` to the card's full capacity).
- From this repository: `boot/BootShim.efi` (SHA-256
  `21fc9efd2090ece34fe681a513cc87f3590265100412b214128b5a12b3cc4981`) and the
  built LK `boot/emmc_appsboot.mbn` (471,008 bytes / `0x72FE0`, SHA-256
  `00ae1b216de0f66bb0b2827836bec1a6f4e4cee99b29a51df1b4d98980158da4dddd85`).
- **A full eMMC backup** (step 2.1) — you need it to go back to Windows.

---

## 2. One-time phone setup (Windows PC)

The Lumia 550 has no Android `aboot` partition. Its chain is
`PBL -> SBL -> Qualcomm UEFI -> Windows Boot Manager`; the port chain-loads LK
from a Windows Boot Manager application (the diagram at the top). Replacing
files alone does nothing: the BCD must select the BootShim entry (2.4), and
BootShim is test-signed, so that entry must skip integrity checks.

### 2.1 Unlock the bootloader and back up the phone

1. Unlock the bootloader with WPInternals (Spec B unlock).
2. **Before anything else**, make a **full eMMC backup** with WPInternals /
   Win32DiskImager and keep it somewhere safe. It contains the phone's
   calibration data and is needed to go back to Windows.

### 2.2 Enter mass storage mode

In WPInternals, choose **Switch to Mass Storage Mode**. The phone now exposes
its GPT partitions over USB. If the phone reboots, put it back in mass storage
mode with WPInternals.

### 2.3 Copy BootShim + LK onto EFIESP

The volume to modify is **EFIESP** (FAT). On Linux (mass storage mode):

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

On Windows, the same operation is a copy/paste in Explorer (enable "file name
extensions" and keep the `.efi` / `.mbn` names).

Paths on EFIESP are case-insensitive. If the exact path differs on your
firmware (some builds use `resetmyphoneapp.efi`), it is the one recorded in the
BCD entry that volume-down launches; `dir /s *.efi` in a Windows shell on that
volume shows the real names. If there is no such file (typical after a desktop
Windows 10 install), skip the `resetphone.efi` replacement and use Option B in
2.4: you only need BootShim on the ESP and `emmc_appsboot.mbn` at the root of
EFIESP.

> `img-out/efiesp/` is produced by `./build-img.sh`, which checks the ELF
> against BootShim's requirements before staging it. If you rebuilt LK, rerun
> the script first; `boot/emmc_appsboot.mbn` is the same bytes, but the staged
> file is what the validation run used.

> To update LK later, replace only `emmc_appsboot.mbn` at the root of EFIESP
> (section 5.2). BootShim scans **all** SimpleFileSystem volumes and loads the
> first `emmc_appsboot.mbn` it finds — keep exactly one copy.

### 2.4 Declare BootShim in the BCD (required)

Do this from the Windows PC while the phone is in mass storage mode. The BCD
is `\EFI\Microsoft\Boot\BCD` on the EFIESP volume; call its drive letter `E:`
below (assign one in Disk Management if needed). Back it up first:

```bat
cd /d D:\EFIESP\EFI\Microsoft\BOOT
copy BCD BCD.bak
bcdedit /store BCD /enum ALL
```

Check that this is the BCD the phone actually boots: it should list the
Windows entry the phone uses. If the phone has a separate ESP (desktop Windows
installs often do), edit the BCD on **that** volume and put BootShim there.

On a **desktop Windows 10** install the installer usually drops the stock
`Reset Phone Application` entry and the volume-down mapping; use Option B.

#### Option A — reuse the Reset Phone entry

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
volume. On Windows 10 Mobile, EFIESP is often mounted as a folder `D:\EFIESP`
inside the Windows volume (`D:`); setting the reset entry to `partition=D:`
makes it load `D:\Windows\System32\Boot\resetphone.efi` from the Windows
partition instead of the EFIESP file, fail, and fall back to Windows. Use the
same `device` shown for `{bootmgr}` (e.g. `\Device\HarddiskVolume37`), or
assign a drive letter to the EFIESP partition in Disk Management:

```bat
bcdedit /store BCD /set %RP% device partition=\Device\HarddiskVolumeXX
```

Make sure the path is the file you actually replaced (some firmwares use
`resetmyphoneapp.efi`). If the entry exists but volume-down is not mapped to
it, map it (volume-down is `custom:54000002`, volume-up `custom:54000001`):

```bat
bcdedit /store BCD /set {bootmgr} custom:54000002 %RP%
```

#### Option B — dedicated BootShim entry (recommended on desktop Windows)

Does not depend on `resetphone.efi` at all. Put BootShim on the same partition
as the BCD and create a boot application entry:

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
BootShim opens that exact file name at the root of every filesystem it can see
and uses the first one found.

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
> `BCD.bak` and the full eMMC backup from 2.1.

---

## 3. Build and write the SD card (Linux host)

### 3.1 Build and flash — the menu (recommended)

```sh
./build-img.sh
```

The interactive menu asks for:

1. the **rootfs variant** — `minimal` (BusyBox + `bash` + `neofetch`, default),
   `alpine` (Alpine Linux v3.25 userspace) or `nuxel` (Debian 13 + systemd +
   NetworkManager + Phosh); minimal/alpine use the same kernel and have the
   `root` and `user` accounts with the password `root`; [nuxel](https://github.com/illdynamics/nuxel) has `root` and
   `quentin` accounts (password `root`). Each variant defaults to the
   minimum SD image that fits its rootfs (256 MiB for minimal/alpine,
   1024 MiB for [nuxel](https://github.com/illdynamics/nuxel));
2. **what to build** — everything (boot images + EFIESP payload + SD image),
   boot images only, or everything + flash;
3. the **SD image size** (MiB) and `/boot` size when building the SD image;
4. the **device** to flash (block-device list) when flashing.

Non-interactive equivalents:

```sh
./build-img.sh                      # everything (default)
./build-img.sh boot                 # boot images + EFIESP payload only
./build-img.sh -r alpine            # everything with the Alpine rootfs
./build-img.sh -r alpine -s 512     # 512 MiB SD image
./build-img.sh -r alpine -w /dev/sdX   # build everything, then flash (asks first)
```

Manual write (equivalent of the menu's flash step):

```sh
lsblk                              # find the card, e.g. /dev/sdb (not /dev/sdb1)
sudo umount /dev/sdX* 2>/dev/null
sudo dd if=img-out/saimaa-sd.img of=/dev/sdX bs=4M conv=fsync status=progress
sync
```

`/dev/sdX` must be **the whole card**, not a partition and not your system
disk: this erases everything on it. Insert the card in the phone **before**
powering it on.

### 3.2 What gets built

`build-img.sh` produces (in `img-out/`):

| File | Content |
|---|---|
| `boot.img` | ramdisk boot image: kernel + appended DTB + gzipped rootfs initramfs; used by `fastboot boot` for card-less tests |
| `boot-rootfs.img` | rootfs boot image: kernel + appended DTB, **no initramfs**; the kernel mounts the card's ext4 `/` directly |
| `saimaa-sd.img` | the two-partition MBR microSD installation (p1 gets `boot-rootfs.img` renamed `boot.img`) |
| `efiesp/` | `resetphone.efi` (BootShim) + `emmc_appsboot.mbn` (LK), staged for EFIESP |

SD card layout (MBR disk signature `0x5341494d` → PARTUUIDs `5341494d-01/-02`):

| Partition | Start | Size (defaults) | FS | Label | Content |
|---|---|---|---|---|---|
| p1 `/boot` | sector 2048 (1 MiB) | 32 MiB (`BOOT_MB=32`) | **ext2** | `SAIMAA_BOOT` | `boot.img` at the partition root (rootfs-mode image); marked bootable |
| p2 `/` | sector 67584 | 223 MiB initially (`SIZE_MB=256`); **expanded on first boot to the end of the card** | **ext4** | `SAIMAA_ROOT` | complete rootfs variant, root-owned |

**Why `/boot` is ext2 and not FAT32:** LK's `fs_boot.c` has no FAT driver; it
mounts **ext2** partitions only and looks for a file whose name starts with
`boot.img` at the partition root. There is no extlinux support in LK.

**Why `/` can be ext4:** the kernel has `CONFIG_EXT4_FS=y`,
`CONFIG_MMC_SDHCI_MSM=y`, `CONFIG_MMC_BLOCK=y`, `CONFIG_MSDOS_PARTITION=y`
built in; LK only reads p1, the kernel mounts p2 via
`root=PARTUUID=5341494d-02`.

**The root filesystem fills the whole card on first boot.** The image is 256
MiB so it fits any card of at least that size. On first boot `rcS` runs
`/usr/sbin/growroot`, which rewrites the MBR p2 size to the last sector of the
card, tells the kernel about it (`BLKPG_RESIZE_PARTITION`) and grows the
mounted ext4 online with the bundled `resize2fs`. It is a no-op on the ramdisk
and on later boots. **This first-boot resize takes a while (bigger card =
longer) and the USB gadget is not up yet during it** — see section 4.2.

Rootfs-mode command line (ramdisk mode uses `rdinit=/init` instead):

```text
console=tty0 console=ttyMSM0,115200n8 loglevel=7 ignore_loglevel \
root=PARTUUID=5341494d-02 rootfstype=ext4 rootwait rw init=/sbin/init panic=10
```

Current outputs (regenerate with `./build-img.sh`):

| File | Size | SHA-256 |
|---|---:|---|
| `img-out/boot.img` (ramdisk) | 44,879,872 bytes | `059446fd04064e17fd80f27e160a1291a093b0d8526ab4bf271485439c08aefa` |
| `img-out/boot-rootfs.img` (rootfs) | 6,027,264 bytes | `92e34429280df81cf7b390dc803d926e20e76e0794ebe60d045684533060e3e9` |
| `img-out/saimaa-sd.img` (minimal) | 268,435,456 bytes | `dd51f6655b00b66713fded2bcfc459c88d1baad2693964fdbd10690b9bc8fc3e` |
| `img-out/saimaa-sd-nuxel.img` ([nuxel](https://github.com/illdynamics/nuxel)) | 1,073,741,824 bytes | `d3411bfe743ed30788b671011494eb62cbb2c429b61770dd0df6113cf7871650` |

(The `alpine` variant produces a different SD image hash; `boot-rootfs.img`
depends only on the kernel/DTB, not on the rootfs variant.) Both boot images
use `kernel/zImage` (5,997,056 bytes, SHA-256
`a949229ba2a08216995da6352835d41d653798f586e0708b57ebbe7b717d76a3`, kernel
version `6.1.0-saimaa`, bootup logo enabled; carries the namespaces,
cgroup v2 controllers and fanotify the [nuxel](https://github.com/illdynamics/nuxel) systemd userspace needs) and the `no-map` DTB (SHA-256
`0eab82ec2edea4e653fda998efed891d6517da0a972bddc676c74e26f46eff0e`, Wi-Fi
WCNSS subsystem enabled).

`boot.img` uses the Android boot-image **format**, but the phone is not
Android: this is simply the container LK parses. Do **not** try to mount it;
to inspect it:

```sh
./unpack-bootimg.sh img-out/boot.img        # zImage, appended.dtb, ramdisk, rootfs/
./unpack-bootimg.sh img-out/boot-rootfs.img # zImage, appended.dtb; ramdisk: none
sfdisk -l img-out/saimaa-sd.img             # SD partition table (no sudo needed)
```

### 3.3 The [nuxel](https://github.com/illdynamics/nuxel) variant (Debian 13 + systemd)

`./build-img.sh -r nuxel-debian13-armhf` builds the "Legacygeddon"
Debian 13 (trixie) armhf image from [Nuxel](https://github.com/illdynamics/nuxel) (systemd + NetworkManager + Phosh). Each
variant now defaults to the **minimum SD image that fits its rootfs**
(256 MiB for minimal/alpine, 1024 MiB for [nuxel](https://github.com/illdynamics/nuxel) — the rootfs is ~920 MiB;
use a card of at least 1 GiB, or `-s` for a bigger one; `growroot` still
expands `/` to the whole card on first boot, with Debian's `resize2fs`).

What it carries from the bring-up work: the 6.1.0-saimaa kernel modules
(`usr/lib/modules/`), the phone's own WCNSS firmware + prima NV
(`usr/lib/firmware/`), the Synaptics touchscreen stack (the rmi4 modules are
loaded deterministically from `/etc/modules-load.d/saimaa.conf`;
systemd-udevd cold-plugs the device, so libinput/Phosh see it), the static
`growroot` helper and `systemd-timesyncd` (enabled, Debian NTP pool — the
phone has no working RTC). The kernel itself carries the namespaces,
cgroup v2 controllers and fanotify systemd needs.

After booting (console login on tty1):

- **Accounts**: `root` and `quentin`, both password `root`.
- **Wi-Fi**: connect once with NetworkManager — it auto-reconnects at every
  boot: `nmcli device wifi connect "SSID" password "PASSPHRASE"`.
- **Clock**: `systemd-timesyncd` steps the clock from the Debian NTP pool
  once the network is up.
- **SSH**: `ssh.service` is enabled with generated host keys; over the USB
  gadget the phone is at 172.16.42.1 (NetworkManager `usb0` profile), so
  `ssh root@172.16.42.1` works from the host.
- **Desktop**: from a tty1 login run `phosh-session` (or
  `LIBGL_ALWAYS_SOFTWARE=1 phosh-session` for software rendering). The
  touchscreen works through libinput (`sudo libinput list-devices`).

The [nuxel](https://github.com/illdynamics/nuxel) rootfs contains `libLLVM.so.19.1` (110.59 MB — the llvmpipe
backend Phosh falls back to for software rendering), which is over
GitHub's 100 MB file limit: it is tracked with **Git LFS**, so clones of
this repository need `git lfs install` (and `git-lfs` installed).

---

## 4. Boot Linux on the phone

### 4.1 Power off, insert the card, launch BootShim

1. **Power off the phone completely** (unplug USB, hold Power until it turns
   off).
2. **Insert the microSD card** written in section 3, before powering it on.
3. **Launch BootShim/LK instead of Windows** — volume-down + Power: hold
   **Volume-down**, press **Power**, and keep holding Volume-down. When the
   phone vibrates, release **Power** but keep holding **Volume-down** until
   BootShim/LK starts. (If you used `displaybootmenu` in 2.4, select **Linux
   (BootShim)** in the boot menu with the volume keys instead.)

   You do **not** need any `fastboot` command: once LK starts, its normal boot
   path scans the SD card first (`fs_boot.c`), finds the ext2 p1 partition and
   boots `/boot/boot.img` automatically. BootShim prints a few lines, copies
   LK, and LK jumps directly to the kernel.

   On the phone the UEFI console is not visible, so a black/blank screen after
   the splash does not mean it failed — and a blue error screen with no text is
   bootmgr reporting a BootShim error.

### 4.2 What you should see (and the first-boot resize)

On the phone panel you should see the UEFI splash / BootShim log, then the
coloured boot stripes, then the kernel log lines, then the console with:

- `Lumia 550 bring-up rootfs ...`
- `/boot mounted from /dev/mmcblk... (read-only)`
- on the first boot on a card larger than 256 MiB: `growroot: ... partition
  expanded ...` followed by `resize2fs ...` output
- `USB networking: 172.16.42.1/24 on usb0` and `bring-up rootfs ready`.

> **First boot on a card larger than 256 MiB:** the `growroot` MBR rewrite +
> `resize2fs` online resize takes a while (the bigger the card, the longer),
> and during it the phone has **not started the USB gadget yet**: `lsusb` may
> show nothing and telnet does not answer. That is normal — keep waiting. Once
> the resize finishes, USB networking and telnet come up normally. On later
> boots `growroot` is a no-op and the boot is quick.

If the screen stays black, the phone may still be running: check `lsusb` for
the RNDIS gadget and try telnet (4.3).

### 4.3 Connect over USB and log in

The phone enumerates as a RNDIS gadget (`0525:a4a2 Netchip Linux-USB Ethernet/
RNDIS Gadget`). On the host:

```sh
lsusb                           # expect 0525:a4a2 Netchip ... RNDIS Gadget
ip a                            # find the new interface (e.g. enp0s20f0u3, usb0)
sudo ip addr add 172.16.42.2/24 dev <usb-net-interface>
sudo ip link set <usb-net-interface> up
telnet 172.16.42.1              # login: root or user, password: root
```

Both accounts (`root` and `user`) have the password `root` (set in
`rootfs/<variant>/etc/shadow`). The panel display stays on the console at the
same time. The UART (`ttyMSM0`, 115200n8) is on the kernel command line but
not wired to a physical connector yet.

> The `alpine` variant ships **without `/etc/securetty`** on purpose: BusyBox
> `login` rejects root logins on any tty not listed there, and `pts/*` (telnet)
> can never be listed. With the file absent, `root` and `user` both log in over
> telnet and on the console.

### 4.4 Verify the install

On the phone shell:

```sh
cat /proc/cmdline               # root=PARTUUID=5341494d-02 ... init=/sbin/init
mount | grep ' /boot '          # p1 ext2 mounted read-only on /boot
ls -l /boot/boot.img            # rootfs-mode boot.img (no initramfs)
df -h /                         # first boot: full card capacity (card - ~33 MiB)
ls -l /usr/sbin/growroot /usr/sbin/resize2fs
neofetch                        # minimal variant: Linux 6.1.0-saimaa on Lumia 550
```

Check persistence: create a file, reboot the same way (volume-down + Power),
and check it is still there:

```sh
echo hello > /root/persist-test
reboot
# after the phone has booted the card again:
cat /root/persist-test
```

---

## 5. Updates and testing

### 5.1 Update the card

Rebuild and re-flash with the menu (`./build-img.sh`), or non-interactively:

```sh
./build-img.sh -r minimal -w /dev/sdX    # or -r alpine
```

### 5.2 Update LK (the bootloader on the phone)

Put the phone in mass storage mode (2.2) and replace **only**
`emmc_appsboot.mbn` at the root of EFIESP with the new `boot/emmc_appsboot.mbn`
(current: 471,008 bytes, SHA-256
`00ae1b216de0f66bb0b2827836bec1a6f4e4cee99b29a51df1b4d98980158da4dddd85`).
Do not touch `resetphone.efi` (BootShim) or anything else on EFIESP. BootShim
loads the first `emmc_appsboot.mbn` it finds on any FAT volume — keep exactly
one copy.

> `fastboot flash EFIESP ...` is an alternative, but the stock LK refuses to
> flash while the battery is below ~3.6 V; mass storage mode has no such check.

### 5.3 Test a kernel without touching the card

With the phone in fastboot (no bootable card inserted → LK falls back to
fastboot; check `fastboot devices`):

```sh
fastboot boot img-out/boot.img     # ramdisk image, loaded in RAM, nothing written
```

This is the card-less path: `img-out/boot.img` contains kernel + DTB + full
initramfs rootfs, so it works without any SD card and validates the kernel,
display, USB gadget and shell. It does **not** exercise the SD controller,
`/boot` partition or persistent ext4 `/`. `fastboot boot
img-out/boot-rootfs.img` requires a card with p2 (`5341494d-02`). If
`fastboot boot` returns, the phone reboots into whatever the eMMC/SD boot path
finds. It is the fastest way to iterate on the DTB.

Expected: the boot splash stays visible, coloured diagnostic stripes appear,
then kernel log lines through `simpledrm`/`fbcon`, the panel stays on the
console, and `telnet 172.16.42.1` gives the login prompt (`root`/`user`,
password `root`).

### 5.4 Rebuild the bootloader and boot images (reference)

LK (`boot/lk_s.elf`) is already built and linked at `0x8FC00000` — not the
stock msm8909 `0x8F600000`, because on a Lumia that slot holds the Windows
UEFI (BootShim runs inside it; same +6 MiB delta as the Lumia 1520 port). To
rebuild:

```sh
./boot/build-lk.sh
# if BootShim prints "Fail: Invalid entry point" / "Failed to allocate memory
# for ELF payload", that address is taken on your firmware:
MEMBASE=0x8fd00000 ./boot/build-lk.sh
```

`build-lk.sh` refuses to install an ELF BootShim cannot load (entry point must
match `MEMBASE`, the entry `LOAD` segment identity-mapped with
`p_filesz == p_memsz`, SD-boot code compiled in). Then re-copy the new
`emmc_appsboot.mbn` to EFIESP (5.2).

Two kernel build invariants (do not break them):

- **vermagic**: the kernel version must match the rootfs modules' vermagic.
  `scripts/setlocalversion` appends a `+` when HEAD is not on an exact git tag;
  the kernel tree is anchored with the annotated tag `saimaa-base` to keep a
  clean `6.1.0-saimaa`. Otherwise every `modprobe` fails and the USB gadget
  never enumerates.
- **display clocks**: the `simple-framebuffer` DTB node must list the seven
  MDSS clocks (`GCC_MDSS_AHB_CLK`, `GCC_MDSS_AXI_CLK`, `GCC_MDSS_BYTE0_CLK`,
  `GCC_MDSS_ESC0_CLK`, `GCC_MDSS_MDP_CLK`, `GCC_MDSS_PCLK0_CLK`,
  `GCC_MDSS_VSYNC_CLK`) and `power-domains = <&gcc MDSS_GDSC>`. Without them,
  Linux's `clk_disable_unused()` / `genpd_power_off_unused()` shut the display
  down at late init and the panel goes gray/black after the kernel log lines.

---

## 6. Going back to Windows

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

## 7. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `mount: unknown filesystem type` on `boot.img` | Normal. `boot.img` is an Android boot container, not a filesystem; use `unpack-bootimg.sh`. |
| Card partition mounts, `boot.img` is there, phone ignores it | The `/boot` partition must be **ext2** (LK does not read FAT/ext4) and `boot.img` must be at its root. Recreate the card with `build-img.sh`; FAT32 is not usable despite looking like a normal EFI boot partition. |
| BootShim: `Fail: Invalid entry point` or `Failed to allocate memory for ELF payload` | LK's link address is occupied. Rebuild with `MEMBASE=...` (5.4). |
| BootShim: `Cannot load this LK image` | The file on EFIESP is not an ARM32 **ELF**, or is truncated. Copy `boot/lk_s.elf` again as `emmc_appsboot.mbn`. |
| BootShim: `LOAD section size inconsistent` | The LK ELF merges `.bss` into the loaded segment (`p_filesz != p_memsz`). Rebuild with `./boot/build-lk.sh`; do not pad the file by hand. |
| Files replaced, but the phone still boots Windows | The BCD never launches BootShim. Replacing `resetphone.efi` only matters if the selected entry points to it; on desktop Windows 10 the Reset Phone entry and volume-down mapping are usually gone. Enumerate the BCD (`bcdedit /store BCD /enum ALL`) and add a dedicated BootShim entry (2.4, Option B). |
| Volume-down at boot always boots Windows, no "!" / reset screen | First check the volume-down key works normally in Windows (volume slider). Then restore the stock `resetphone.efi` and retry: if the stock reset screen still does not appear, the boot firmware/BCD is not invoking the reset entry (check `custom:54000002` on `{bootmgr}` and that the entry `path` matches the real file, `resetphone.efi` or `resetmyphoneapp.efi`). If the stock screen appears, the key and BCD are fine and BootShim is being rejected or failing: re-check `testsigning`/`nointegritychecks` on the entry and `{bootmgr}`, secure boot state in WPInternals, and the LK link address (5.4). |
| Reset app worked before, but with BootShim volume-down just reaches Windows | BootShim is skipped or fails and bootmgr falls back to the default Windows entry. If the boot takes about 5 s longer than normal (BootShim's built-in error delay), BootShim ran and failed: check `emmc_appsboot.mbn` (ELF, same bytes as current `boot/lk_s.elf`, EFIESP root, only copy) then retry another `MEMBASE`. If there is no delay, bootmgr never loaded it: `testsigning`/`nointegritychecks` missing on the reset entry or `{bootmgr}`, secure boot still on, or wrong `path`/`device partition=` in BCD. |
| Entry selected but Windows still starts | BootShim is test-signed: check `testsigning yes` and `nointegritychecks yes` on the entry and on `{bootmgr}` (2.4). |
| Blue error screen / reboot loop right after selecting BootShim | Bootmgr ran BootShim, BootShim returned an error, and bootmgr displayed its error screen. A persistent `bootsequence` then loops. Restore `BCD.bak` from WPInternals mass storage mode, clear `bootsequence`, and check: `emmc_appsboot.mbn` is the current LK ELF at the root of EFIESP (471,008 bytes, SHA-256 `00ae1b21...`), no other volume has a stray `emmc_appsboot.mbn`, and the link address is free (rebuild with another `MEMBASE`, 5.4). Use `custom:54000002` instead of `bootsequence` for the retry. |
| No fastboot after selecting BootShim | Check `emmc_appsboot.mbn` is an ELF at the root of a FAT volume (EFIESP), and that the entry's `path`/`device partition=` point to the BootShim file. If the UEFI prints an error, it may be invisible on the phone; LK should still enumerate as fastboot. |
| Volume-down boot always lands in fastboot, never boots the SD card | Hardware-validated cause: volume-down is wired to the PMIC RESIN pin; LK reported `KEY_VOLUMEDOWN` from RESIN (`pm8x41_resin_status()`) and `aboot_init()` skipped the normal boot path. Fixed in LK (`msm8909: do not report PMIC RESIN as volume-down`): re-copy the current LK to EFIESP (5.2). The LK log of the last boot is readable below. |
| First boot from the card: no USB, telnet does not answer, boot looks slow | Normal on the first boot of a card larger than 256 MiB: `growroot` + `resize2fs` expand `/` online before `rcS` starts the USB gadget. Wait for `bring-up rootfs ready` on the console (or simply keep waiting a couple of minutes); USB networking and telnet come up afterwards. On later boots the resize is a no-op and the boot is quick. |
| `Login incorrect` for root over telnet (alpine variant, images older than the securetty fix) | BusyBox `login` checks `/etc/securetty` for root logins; the file never lists `pts/*`, so telnet (pts) logins as root are rejected before the password prompt. `rootfs/alpine` now ships without `/etc/securetty` (absent = allow); rewrite old cards with `./build-img.sh`. The `root`/`user` shadow lines were also fixed to canonical 9-field entries (the old ones claimed `max=7`, i.e. an expired password). |
| LK starts but `Unable to load boot.img from ext2` | No ext2 partition with `boot.img` on the SD, or the card is not detected. Check that p1 is ext2 with `boot.img` at its root. |
| Kernel panics with `VFS: Cannot open root device "PARTUUID=5341494d-02"` or `Unable to mount root fs` | p2 is missing or the card does not have the expected MBR disk signature `0x5341494d` (`PARTUUID=5341494d-02`). Recreate the card with `build-img.sh`; check `sfdisk -l` and whether the kernel sees the card (`dmesg | grep -i mmc`). The same kernel boots fine from the ramdisk image, so the card is the suspect, not the kernel. |
| Card boots into the ramdisk/no persistent root, or an old single-partition image | `/boot/boot.img` on p1 must be the **rootfs-mode** image (`boot-rootfs.img`, 5,908,480 bytes, no initramfs), not the ramdisk `img-out/boot.img`. `build-img.sh` copies the right one; rewrite old cards. |
| `/boot` is empty or not mounted in Linux | `rcS` probes `/dev/mmcblk*p1` for an ext2 filesystem containing `boot.img` and mounts it read-only. Check `dmesg | grep -i mmc` and that p1 is ext2 label `SAIMAA_BOOT`. BusyBox `mount` does not resolve `PARTUUID=`, so `/etc/fstab` alone is not used by `rcS`. |
| `/` is still 223 MiB on a larger card (`df -h /`) | At boot `rcS` runs `/usr/sbin/growroot`, which rewrites MBR p2 to the card end and resizes ext4 online (`BLKPG_RESIZE_PARTITION`, then `/usr/sbin/resize2fs /dev/mmcblk*p2`). Check the boot console for `growroot:`/`resize2fs` lines, `dmesg | grep -i mmc`, and `sfdisk -l /dev/mmcblk0` (p2 should end at the last sector). If the MBR update succeeded but the live resize failed, a reboot finishes the job; you can also run `/usr/sbin/growroot` manually as root. |
| BootShim log shows `Payload image size: 0x...` not matching the local LK | BootShim loaded a different LK. The current `boot/lk_s.elf` is 471,008 bytes = `0x72FE0` (SHA-256 `00ae1b21...`). BootShim scans **all** SimpleFileSystem volumes and loads the first `emmc_appsboot.mbn` it finds: replace the copy on EFIESP with `img-out/efiesp/emmc_appsboot.mbn` and remove any stray old copy on other FAT volumes. |
| BootShim log shows `Jump to address 0x000C7E...` instead of `0x8FC00000` | Harmless BootShim printf bug (`%x` on a 64-bit variable). The actual allocation is the `Allocate memory at 0x8FC00000` line; the jump target is still `0x8FC00000`. |
| Kernel resets/panics immediately | Wrong or missing DTB; check the DTB and the command line in `img-out/boot-info.txt` (ramdisk) or `img-out/boot-rootfs-info.txt` (rootfs). |
| No display / no UART | The panel and MDSS are alive: the UEFI splash/BootShim log stays visible while LK runs, and `fastboot oem mdpstat` confirmed the UEFI scan-out is `MDP_DMA_P_BUF_ADDR=0x80400000`, 720x1280, stride 2880 (`config=0x0418213f`), not the DTB's `0x83200000`. The current LK copies that buffer to `0x83200000` and repoints the register before loading the kernel (validated on hardware). UART1 (`ttyMSM0`) is still unvalidated; there is no native MDSS/DSI panel driver yet. |
| BootShim log lines appear, then the screen goes black, but `fastboot devices` lists the phone | Hardware-validated cause: with an empty panel name, `oem_panel_select()` falls back to a hw-id default and `target_display_init()` reprogrammed MDSS for a panel the Lumia does not have, blanking the UEFI splash at handoff. Fixed in `aboot.c`: display init is skipped unless a panel name is explicitly given; manual probing remains via `fastboot oem disp-on`. Re-copy the current LK to EFIESP if this still happens. |
| `fastboot oem ...` answers `(bootloader) unknown command` | The LK on EFIESP predates the diag commands (`oem mdpstat`, `oem movefb`, ...). Compare the BootShim log's `Payload image size:` (hex) with `stat -c %s boot/lk_s.elf` (decimal), re-copy `img-out/efiesp/emmc_appsboot.mbn` to the root of every FAT volume, and remove any stray older copies. |
| After a real `fastboot boot` the panel shows coloured stripes, then kernel log lines, then the console stays on screen; `lsusb` shows a RNDIS gadget and telnet works | This is the current expected behaviour. The panel used to go gray after the kernel logs because `clk_disable_unused()` and `genpd_power_off_unused()` turned off the MDSS clocks and `MDSS_GDSC` at late init; fixed by listing the seven MDSS clocks and `power-domains = <&gcc MDSS_GDSC>` on the `simple-framebuffer` node. A black screen + missing USB was the earlier kernel/module vermagic mismatch (`6.1.0-saimaa+` vs `6.1.0-saimaa`), fixed by the annotated tag `saimaa-base`. |
| After a real `fastboot boot` the screen stays black, the phone vanishes from USB, then re-enumerates by itself ~30 s later | The kernel was entered and died early: silent panic (`panic=10` reboot) or watchdog reset. A persistent `{bootmgr} bootsequence` pointing at the BootShim entry brings the phone back to LK automatically. Watch `sudo dmesg -w`: repeating `USB disconnect -> Lumia BootMgr -> 18d1:d00d` cycles confirm a reboot loop; a single transition followed by permanent silence indicates a hard hang instead. |

### Reading the LK log

LK keeps the last boot's log in a 4 KiB circular buffer, readable from
fastboot:

```sh
fastboot oem lk_log
fastboot get_staged lklog.txt
```

### Diagnosing a silent boot (LK diag runbook)

The LK in `boot/msm8909-lk2nd` carries diagnostic fastboot OEM commands. On a
freshly started LK, `dryboot` defaults to 0; the flag resets whenever LK
restarts.

0. `fastboot oem mdpstat` — dumps the live MDP/MDSS scan-out registers
   (`DMA_P_BUF_ADDR`, `DMA_P_SIZE`, stride, `DMA_P_CONFIG`, DSI enable/timing,
   RGB1 overlay, `dma_kick`). Observed on hardware: `dma_p config=0x0418213f`,
   `fb base=0x80400000 720x1280 stride=2880`, `dsi en=0x00000000`, RGB1 empty.
1. `fastboot oem fbstat [addr]` — nonzero census of the framebuffer at `addr`
   (default `0x83200000`). On real hardware this reported the region essentially
   empty: the live splash buffer lives somewhere else in DRAM.
2. `fastboot oem fillfb [color] [addr] [bytes]` — paint candidate memory to
   eyeball-test addresses. `fastboot oem movefb [dst] [bytes] [kick]` — copies
   the current `MDP_DMA_P_BUF_ADDR` buffer to `dst` (default `0x83200000`) and
   repoints the register; the current LK runs this relocation automatically
   before loading the kernel.
3. Finding the real framebuffer:
   a. `fastboot oem scanfb <startHex> <endHex> [minrun]` — walks DRAM and
   reports runs of identical nonzero words (the solid logo squares of the
   frozen UEFI splash are exactly such runs). Cross-check with `fbstat`,
   confirm visually with `fillfb`.
   b. Once proven, the DTS's `simple-framebuffer` at `0x83200000` is used as
   the relocation target (`diag_fb_preserve()`); simpledrm/fbcon then own the
   same buffer MDSS keeps scanning, so the console appears on the
   frozen-screen session.
4. `fastboot oem disp-on` — runs `target_display_init()` and reports the
   selected panel name; an empty or unknown panel means this LK has no panel
   driver for the 550, as expected.
5. `fastboot oem dryboot 1` + `fastboot boot img-out/boot.img` — LK prepares
   the final DTB/cmdline but does **not** jump into the kernel;
   `fastboot get_staged final.dtb` retrieves the exact DTB for offline
   inspection. `fastboot oem dryboot 0` resumes real boots.
6. `fastboot oem keepdisp 1` before a real boot keeps LK from calling
   `target_display_shutdown()` — test this to see whether the blank-out at the
   handoff comes from LK itself.

Display console facts for the current kernel (6.1-based): `CONFIG_SYSFB_SIMPLEFB`
cannot be enabled on ARM, but it is not needed — this tree's
`drivers/of/platform.c` creates a platform device from the `simple-framebuffer`
node under `/chosen`, the built-in `simpledrm` binds it, `DRM_FBDEV_EMULATION`
provides the fbdev, and `fbcon` takes over `console=tty0`. The display stays
alive because the `simple-framebuffer` node claims the MDSS clocks and
`MDSS_GDSC`. Linux still has no mainline MDSS/DSI panel driver for the Lumia
550; UART1 is still unvalidated on a physical connector.

---

## 8. What is still missing

Validated on hardware: the full BootShim → LK → Linux chain, booting from the
microSD card (both rootfs variants) with the first-boot `growroot` expansion,
the panel console, the RNDIS gadget and the telnet login.

What is still missing for a usable port:

- **Native display driver**: the display still uses the scan-out and panel/DSI
  init performed by LK/UEFI, kept alive by `simpledrm`; a mainline MDSS/DSI
  panel driver for the Lumia 550 is not written yet.
- The Lumia 550 panel/touchscreen controller, Bluetooth (the WCN3610 combo's
  BT side), modem, audio, sensors and exact regulator constraints.
- systemd is not used yet: the rootfs is a minimal BusyBox + `bash`/`neofetch`
  userspace (`minimal`) or an Alpine Linux v3.25 userspace (`alpine`), both on
  the persistent ext4 `/` of the SD image. A full systemd rootfs could be
  built on that real filesystem later.

The LK side accepts mainline `/memory@...` nodes; copy the rebuilt
`emmc_appsboot.mbn` to EFIESP or LK will stop before starting the kernel.