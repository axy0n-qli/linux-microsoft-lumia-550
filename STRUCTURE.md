# Project Structure

This document describes the directory layout of the **Linux for Microsoft Lumia 550** repository and the purpose of its main components.

> [!WARNING]
> **Kernel + userspace boot, panel display, SD card boot, USB gadget and telnet shell working**
>
> The project is still under development. BootShim + LK are validated on a physical Microsoft Lumia 550 (BootShim log remains visible, LK fastboot enumerated over USB), the live display scanout is relocated from `0x80400000` to `0x83200000` while keeping the splash, and the kernel draws its early stripes and kernel log lines on the panel via `simpledrm`/`fbcon`. The `simple-framebuffer` node claims the MDSS clocks and `MDSS_GDSC` so the display stays alive after Linux's late initcall cleanup (the console remains visible). The kernel boots fully to userspace, the USB gadget (RNDIS, `g_ether`) enumerates and a root telnet shell works. A two-partition microSD installation is generated and checked locally (p1 `/boot` ext2 with the rootfs-mode `boot.img`, p2 `/` ext4 with the rootfs, expanded on first boot to fill the whole card by `growroot` + bundled `resize2fs`, tested offline under `qemu-arm`); booting from the card is now validated on physical hardware (LK boots the rootfs-mode `boot.img` from ext2 p1, the kernel mounts ext4 p2 as `/`, and the first-boot `growroot` online resize expands `/` to the whole card — during that resize the USB gadget is not up yet, afterwards everything works). The reason the card never booted was found and fixed in LK: volume-down is wired to the PMIC RESIN pin, so the key-based BootShim entry made LK report "volume-down pressed" and skip the normal boot path for fastboot; RESIN is no longer treated as volume-down. The display still relies on LK's panel/DSI setup; Wi-Fi (the WCN3610 on the WCNSS subsystem) associates with a WPA2 network and reaches the internet with the phone's own stock firmware, the Synaptics touchscreen (RMI4 over I2C5) produces multitouch events, and a mainline MDSS/DSI panel driver and the other hardware drivers (Bluetooth, modem, audio, sensors, storage) are not written yet. This project is unofficial and not affiliated with Microsoft; installing it modifies the bootloader and storage of the phone and can brick the device — back it up first, and the author is not responsible for damaged devices.

## Repository Overview

```text
linux-microsoft-lumia-550/
├── boot/
├── firmware/
├── kernel/
├── rootfs/
│   ├── minimal/
│   └── alpine/
├── .gitignore
├── .gitmodules
├── LICENSE
├── README.md
├── STRUCTURE.md
├── INSTALL.md
├── build-img.sh
├── unpack-bootimg.sh
├── growroot.c
└── device.json
```

## Directories

### `boot/`

Contains bootloader-related files and resources used by the project.

- `BootShim.efi` - UEFI application that chain-loads LK from the EFIESP partition (`imbushuo/boot-shim`, `elf-loader-pre3`).
- `lk_s.elf` / `emmc_appsboot.mbn` - LK built for MSM8909 and linked at `0x8FC00000`; the second file is the same ELF under the name BootShim looks for.
- `lk`, `lk.bin` - debug and flat builds, not used by BootShim.
- `build-lk.sh` - rebuilds LK from `msm8909-lk2nd/`, with a configurable `MEMBASE`.
- `msm8909-lk2nd/` - bootloader sources (submodule), with local commits: microSD slot (SDC2) initialization and RESIN no longer reported as volume-down (fixes the SD boot being skipped for fastboot). The temporary `DBG` traces used to diagnose that issue were removed after hardware validation.

### `firmware/`

Contains firmware-related files and device-specific resources.

- `firmware/dts/qcom-msm8909-msft-lumia-saimaa.dts` + `.dtb` - minimal
  `microsoft-saimaa` device tree (simple framebuffer, eMMC/SD, USB, RPM,
  UART1), compiled against the mainline 6.1 MSM8909 includes. `fastboot oem
  mdpstat` measured the live UEFI scan-out at `0x80400000`; LK copies that
  scan-out to the DTB's `0x83200000` reserved region and repoints
  `MDP_DMA_P_BUF_ADDR` before loading the kernel (validated on hardware). The
  `simple-framebuffer` node also claims the MDSS clocks (`GCC_MDSS_AHB/AXI/
  BYTE0/ESC0/MDP/PCLK0/VSYNC_CLK`) and `MDSS_GDSC`, so `simpledrm` keeps
  LK's display scan-out alive across `clk_disable_unused()` and
  `genpd_power_off_unused()`.
- `firmware/dts/qcom-msm8909-nokia-*.dtb` - Nokia MSM8909 DTBs kept as
  reference only; the Lumia 550 does not boot with them.

Firmware compatibility and hardware requirements are still being investigated.

### `kernel/`

Contains the Linux kernel sources, configuration, and related files used for the Lumia 550 port.

The kernel is intended for the Qualcomm MSM8909 platform.

### `rootfs/`

Contains the root filesystems used to provide the Linux userspace environment, one directory per variant (selected with `./build-img.sh -r minimal|alpine` or its menu).

- `rootfs/minimal/` - the bring-up default: BusyBox `sh`, Alpine armhf `bash` 5.3.9 with its musl/readline/ncurses libraries and `/usr/bin/env`, `neofetch`, the static `usr/sbin/growroot` helper, Alpine armhf `usr/sbin/resize2fs` 1.47.4 with `libext2fs`/`libe2p`/`libcom_err` in `usr/lib`, the `wpa_supplicant`/`wpa_cli` stack, the phone's own WCN3610 WCNSS firmware (`lib/firmware/wcnss.mdt`), a generic prima NV set (`lib/firmware/wlan/prima/`), the Alpine CA store (`ca-certificates`), a busybox `udhcpc` DHCP script, `/usr/local/bin/wifi-start` (auto Wi-Fi connect from `rcS`) and `/usr/local/bin/time-sync` (NTP clock step at boot, the phone has no working RTC).
- `rootfs/alpine/` - Alpine Linux v3.25 armv7 minirootfs (busybox, `apk`, musl), with the same 6.1.0-saimaa kernel modules, `growroot`/`resize2fs` (copied from `minimal`, plus a `libc.musl-armhf.so.1` alias for the loader), a static busybox (`usr/lib/busybox-static`) providing `telnetd` (the Alpine busybox has no telnetd applet), `wpa_supplicant`/`wpa_cli`, the phone's own WCN3610 WCNSS firmware (`lib/firmware/wcnss.mdt`, extracted from the stock Windows image), a generic prima NV set (`lib/firmware/wlan/prima/`), the Alpine CA store (`ca-certificates`), `/usr/local/bin/wifi-start` (auto Wi-Fi connect from `rcS`) and `/usr/local/bin/time-sync` (NTP clock step at boot, the phone has no working RTC).
- `rootfs/nuxel-debian13-armhf/` - the "Legacygeddon" Debian 13 (trixie) armhf userspace from [Nuxel](https://github.com/illdynamics/nuxel) (systemd, NetworkManager, wpa_supplicant, Phosh, OpenSSH, e2fsprogs), carrying the same 6.1.0-saimaa kernel modules under `usr/lib/modules/`, the phone's own WCNSS firmware (`usr/lib/firmware/wcnss.mdt`) with the generic prima NV set (`usr/lib/firmware/wlan/prima/`), the static `growroot` helper (from `minimal`; `resize2fs` comes from Debian's e2fsprogs), `/etc/modules-load.d/saimaa.conf` (deterministic Wi-Fi/touchscreen/gadget module loading), `systemd-timesyncd` (enabled, Debian NTP pool — the phone has no working RTC), `root` and `quentin` accounts (password `root`), generated sshd host keys with `ssh.service` enabled, and a NetworkManager `usb0` profile (static 172.16.42.1/24, matching the bring-up USB convention). Wi-Fi connects through NetworkManager (`nmcli device wifi connect ...`, auto-reconnect at boot); the desktop is Phosh (`phosh-session`). `libLLVM.so.19.1` (110.59 MB, the llvmpipe backend Phosh falls back to) is over GitHub's file limit and tracked with Git LFS — clones need `git lfs install`. Awaiting hardware validation.

A variant is used in two ways: packed into the self-contained ramdisk `img-out/boot.img` (initramfs, PID 1 = `/init`), or copied to the ext4 `/` partition of the two-partition microSD image (`build-img.sh`) where the kernel starts `/sbin/init` -> `/bin/busybox` (BusyBox init reads `/etc/inittab` and runs `/etc/init.d/rcS`). Both variants have the `root` and `user` accounts (password `root`) and run telnetd on 172.16.42.1. On a real SD install `rcS` runs `growroot`, which expands MBR p2 and the mounted ext4 `/` to the full card capacity on first boot (no-op on the ramdisk).

## Main Files

| File | Description |
|---|---|
| `.gitignore` | Specifies files and directories ignored by Git. |
| `.gitmodules` | Defines the repository's Git submodules. |
| `LICENSE` | Project license information. |
| `README.md` | Project overview, status, and general information. |
| `INSTALL.md` | Step-by-step installation: boot image, SD card, BootShim + LK on EFIESP, restore. |
| `STRUCTURE.md` | Documentation of the repository layout. |
| `build-img.sh` | Builds every install artifact: the boot containers (`img-out/boot.img` ramdisk + `img-out/boot-rootfs.img` with no initramfs and `root=PARTUUID=...`), the EFIESP payload (`img-out/efiesp/`: BootShim + LK) and the two-partition MBR microSD installation image (`img-out/saimaa-sd.img`: p1 `/boot` ext2 `SAIMAA_BOOT` with the rootfs-mode `boot.img`, p2 `/` ext4 `SAIMAA_ROOT` with the full rootfs). Interactive menu without arguments (rootfs variant `minimal`/`alpine`, size, build/flash choice, target device) or flags (`-r`, `-s`, `-b`, `-o`, `-w`); `boot` builds only the boot images + EFIESP payload; `--write` writes the SD image to a card. |
| `unpack-bootimg.sh` | Extracts kernel/DTB/ramdisk (or reports no ramdisk for rootfs-mode images) for inspection or development. |
| `growroot.c` | Source of the static armhf first-boot helper `rootfs/minimal/usr/sbin/growroot` (copied into the `alpine` rootfs too): rewrites MBR p2 to the end of the SD card, calls `BLKPG_RESIZE_PARTITION` and execs `resize2fs` to grow `/` online. Supports `--mbr-only <image> <partno>` for offline testing. |

## Build Scripts

### `build-img.sh`

Builds every install artifact for the Lumia 550. Run without arguments for the interactive menu (rootfs variant — `minimal` or `alpine` — SD image size, build/flash choice and, when flashing, the list of block devices to choose from), or use the flags `-r minimal|alpine`, `-s SIZE_MB`, `-b BOOT_MB`, `-o OUT`, `-w DEV` and the positional targets `boot`/`sd`/`all` for non-interactive runs. It appends the board DTB to `zImage` and produces the two boot containers: the ramdisk `img-out/boot.img` (the selected rootfs variant packed into a gzipped newc initramfs, cmdline `rdinit=/init`, used by `fastboot boot` for card-less tests) and `img-out/boot-rootfs.img` (no initramfs, cmdline `root=PARTUUID=5341494d-02 rootfstype=ext4 rootwait rw init=/sbin/init` so the kernel mounts the microSD ext4 `/` directly — this image depends only on the kernel/DTB, not on the rootfs variant). It stages the EFIESP payload (`img-out/efiesp/`: `resetphone.efi` = BootShim, `emmc_appsboot.mbn` = LK ELF, checked against BootShim's requirements) and creates the two-partition MBR microSD installation `img-out/saimaa-sd.img` (default 256 MiB): LK's `fs_boot.c` only reads ext2 and looks for `boot.img` at a partition root, so p1 `/boot` is ext2 (label `SAIMAA_BOOT`, 32 MiB) holding the rootfs-mode boot image as `boot.img`, and p2 `/` is ext4 (label `SAIMAA_ROOT`) populated from the selected rootfs variant; the deterministic MBR disk signature `0x5341494d` gives p2 its PARTUUID `5341494d-02`, and both partitions are verified with `e2fsck`/`debugfs`. BootShim itself does not read `boot.img`; it starts LK, which then boots the image. On first boot the bundled `growroot` + `resize2fs` expand p2 and the ext4 `/` to fill the whole card. `./build-img.sh boot` builds only the boot images + EFIESP payload; `DISK=/dev/sdX ./build-img.sh --write` optionally writes the SD image to a card (destructive, asks first; writing an image directly to a physical device can erase existing data). The script relies on external tools (mkbootimg, mke2fs, sfdisk, fakeroot, e2fsck, debugfs) and a suitable device tree (auto-detected from `firmware/dts/`).

### `unpack-bootimg.sh`

Extracts the contents of an Android boot image (kernel, appended DTB, and ramdisk/rootfs when present) for inspection or further development. For rootfs-mode images it reports that there is no ramdisk.

## Device Configuration

### `device.json`

Stores metadata and configuration associated with the target device.

It is intended to describe information such as:

- Device name and codename.
- CPU architecture.
- Platform information.
- Porting status.
- Maintainer information.

Some fields may still contain preliminary or unverified values.

## Development Notes

The repository layout is subject to change as development progresses.

Directories and scripts may be reorganized, added, or removed as the port evolves.

**Linux boots to userspace on the Lumia 550, the panel display/console stays up through `simpledrm`/`fbcon` on LK's relocated scan-out (with the MDSS clocks and `MDSS_GDSC` kept on), and the USB gadget (RNDIS) + telnet shell are validated on physical hardware via the ramdisk image. The two-partition microSD image (ext2 `/boot` + ext4 `/`, with first-boot `growroot` expansion to the full card) boots on the phone and is validated on hardware. Wi-Fi (the WCN3610) associates with a WPA2 network and reaches the internet with the phone's own stock firmware, and the Synaptics touchscreen (RMI4 over I2C5) produces multitouch events. A mainline MDSS/DSI panel driver and the other hardware components (Bluetooth, modem, audio, sensors, storage) are not yet working.**
