# Linux for Microsoft Lumia 550

A Linux port for the **Microsoft Lumia 550 (microsoft-saimaa)**, based on the Qualcomm Snapdragon 210 (MSM8909) platform.

> [!WARNING]
> **Unofficial project — not affiliated with, endorsed by, or supported by Microsoft.**
>
> Installing this modifies the phone's boot chain (EFIESP: BootShim + LK) and
> writes a full SD card image. That carries real risks: a failed flash, a wrong
> file or a power loss during installation can **brick the device**. **Back up
> your phone and the full eMMC first** (see INSTALL.md), keep the stock files,
> and do not erase Windows without a backup. Use at your own risk: **I'm not
> responsible for bricked or damaged devices.**
>
> - **BootShim + LK work on a physical Lumia 550**: the UEFI splash stays visible and LK enumerates over USB as a fastboot device (`fastboot devices`).
> - **The kernel boots fully to userspace**: `fastboot boot img-out/boot.img` reaches the BusyBox `/init`, runs `rcS`, and the system stays up.
> - **The panel display works**: LK moves the live UEFI scan-out from `0x80400000` to the DTB-reserved `0x83200000`; the DTB makes the `simple-framebuffer` device claim the MDSS clocks and `MDSS_GDSC`, so `simpledrm`/`fbcon` keep the bootloader's scan-out alive and the console stays visible after boot.
> - **The USB gadget works**: `g_ether` binds to the ChipIDEA controller and the phone enumerates as a RNDIS Ethernet gadget (`0525:a4a2 Netchip Linux-USB Ethernet/RNDIS Gadget`); `telnet 172.16.42.1` gives a login prompt (accounts `root` and `user`, password `root`).
> - **The two-partition microSD install is generated and validated locally**: `./build-img.sh` builds p1 `/boot` ext2 (label `SAIMAA_BOOT`, holding the rootfs-mode `boot.img`) and p2 `/` ext4 (label `SAIMAA_ROOT`, full rootfs). The rootfs-mode boot image mounts `/` with `root=PARTUUID=5341494d-02 rootfstype=ext4 rootwait rw init=/sbin/init`. On first boot `rcS` runs `growroot` to expand p2 and the ext4 `/` to fill the whole SD card (tested offline under `qemu-arm` on a 1 GiB image copy: MBR p2 rewrite + `resize2fs` growth, `e2fsck` clean). The image passes local `e2fsck`/`debugfs`/MBR checks, and **booting from the card is validated on physical hardware**: LK scans the card, boots the rootfs-mode `boot.img` from ext2 p1, the kernel mounts ext4 p2 as `/`, and the first-boot `growroot` expansion of `/` to the whole card works (that resize takes a while and the USB gadget is not up yet during it; afterwards RNDIS + telnet work).
> - **The cause of the SD card not booting was found and fixed in LK**: on the Lumia 550 volume-down is wired to the PMIC RESIN pin, so every key-based boot (volume-down + power, the BootShim entry) made LK report "volume-down pressed" and jump straight to fastboot, skipping the microSD boot entirely (LK log: `DBG normal_boot fb=1 rec=0` on a cold boot). LK no longer interprets RESIN as volume-down; the card boot now works on hardware (validated).


## About

The goal of this project is to bring Linux to the Microsoft Lumia 550, replacing its original Windows-based environment with a Linux-based system.

This repository contains the components and scripts required to prepare a Linux boot image and an SD card image for the device.

## Install
See [INSTALL.md](INSTALL.md)


## Repository structure

For a detailed explanation of the repository layout, see [STRUCTURE.md](STRUCTURE.md).

## Current development status

<kbd>Kernel + userspace boot, panel display, SD card boot, USB gadget (RNDIS) and telnet shell working</kbd>

Validated on physical hardware (Microsoft Lumia 550):

- BootShim is launched from the Windows BCD reset entry and prints its log.
- LK starts, keeps the UEFI splash/BootShim log visible, and exposes fastboot over USB (`fastboot devices`).
- `fastboot oem mdpstat` confirms the live MDSS scan-out: `MDP_DMA_P_BUF_ADDR=0x80400000`, 720x1280, stride 2880, `DMA_P_CONFIG=0x0418213f`.
- `fastboot oem movefb` and the automatic relocation copy that buffer to `0x83200000` and repoint `MDP_DMA_P_BUF_ADDR`; the boot splash is preserved and the kernel's diagnostic stripes appear on the panel.
- **The kernel boots fully to userspace**: `fastboot boot img-out/boot.img` reaches the BusyBox `/init`, runs `rcS`, and the system stays up.
- **The phone boots from the microSD card**: with the card inserted, the volume-down BootShim entry reaches LK's normal boot path, which finds the rootfs-mode `boot.img` on ext2 p1 and boots it; the kernel mounts ext4 p2 as `/`, and `neofetch` over telnet reports `Linux 6.1.0-saimaa` with the persistent root. On first boot on a larger card, `growroot` expands `/` to the whole card; during that resize the USB gadget is not up yet — wait for `bring-up rootfs ready`, then RNDIS + telnet work.
- **The panel display works**: the `simple-framebuffer` node claims the MDSS clocks and `MDSS_GDSC` in the DTB, so `simpledrm`/`fbcon` keep LK's scan-out active and the console remains visible after the kernel logs. (The display is still using LK's panel/DSI setup; Linux has no mainline MDSS/DSI panel driver for the 550 yet.)
- **The USB gadget works**: `g_ether` (RNDIS) binds to the ChipIDEA controller and the phone enumerates as `0525:a4a2 Netchip Linux-USB Ethernet/RNDIS Gadget`. The host gets a `usb0` interface; `rcS` sets `172.16.42.1/24` and starts `telnetd`.
- **A shell is reachable**: `telnet 172.16.42.1` (login as `root` or `user`, password `root`).
- **Wi-Fi works**: the Qualcomm WCN3610 (WCNSS/pronto subsystem) is brought up by the backported wcn36xx driver with the phone's own stock WCNSS firmware (`lib/firmware/wcnss.mdt`); `wlan0` associates with a WPA2 network, gets a DHCP lease and reaches the internet (validated on hardware; 2.4 GHz band only). Wi-Fi auto-connects at boot once `/etc/wpa_supplicant.conf` exists (both variants).
- **The touchscreen works**: the Synaptics RMI4 controller (product PLG0490-01, identified from the Windows ACPI device `TSC1`/`MSHW1003`) is driven by the in-kernel rmi4 stack over I2C5 (`syna,rmi4-i2c`, address 0x4B, interrupt gpio13); multitouch events are validated on hardware (`input0`).

Not implemented yet / known limitations:

- **Panel driver**: the console relies on the scan-out and panel init done by LK/UEFI; a mainline MDSS/DSI panel driver for the Lumia 550 is not written yet.
- UART1 (`ttyMSM0`) is the second kernel console but is not wired to a physical connector yet.
- Kernel drivers, Bluetooth, modem, audio and sensors.

Build note (reproducibility): the kernel and the rootfs modules must share the same vermagic. `scripts/setlocalversion` appends a `+` to the version when HEAD is not on an exact git tag, which broke every `modprobe` (kernel `6.1.0-saimaa+` vs modules `6.1.0-saimaa`) — this was what kept the USB gadget from enumerating. The kernel tree is anchored with an annotated tag (`saimaa-base`) so the version is a clean `6.1.0-saimaa`, matching the modules.

Design note: `rootfs/` ships three variants: `minimal` (BusyBox + `bash` + `neofetch`, the bring-up default), `alpine` (Alpine Linux v3.25 armv7 minirootfs, same kernel) and `nuxel-debian13-armhf` (the "Legacygeddon" Debian 13 trixie armhf userspace from [Nuxel](https://github.com/illdynamics/nuxel), with systemd + NetworkManager + Phosh, carrying the same kernel modules, WCNSS firmware and touchscreen stack); `./build-img.sh -r minimal|alpine|nuxel-debian13-armhf` (or its interactive menu) selects one. The minimal and alpine variants have the `root` and `user` accounts with the password `root` and boot with telnetd on 172.16.42.1; the [nuxel](https://github.com/illdynamics/nuxel) variant has `root` and `quentin` accounts (password `root`), uses systemd (console login, sshd, NetworkManager for Wi-Fi) and needs a larger SD image (its rootfs is ~920 MiB; each variant defaults to the minimum SD image that fits it — 256 MiB for minimal/alpine, 1024 MiB for [nuxel](https://github.com/illdynamics/nuxel)). The minimal userspace is not systemd. `bash` (with its musl/readline/ncurses libraries and `/usr/bin/env`) is bundled so bash scripts such as `neofetch` run. LK has no FAT driver, so the real card install uses a two-partition MBR layout: p1 `/boot` **ext2** (label `SAIMAA_BOOT`, not FAT32) containing the rootfs-mode `boot.img` (no initramfs), and p2 `/` **ext4** (label `SAIMAA_ROOT`) containing the full rootfs. The kernel mounts p2 with `root=PARTUUID=5341494d-02 rootfstype=ext4 rootwait rw init=/sbin/init`, and `rcS` mounts p1 read-only at `/boot`. On first boot `rcS` runs `/usr/sbin/growroot` (static binary from `growroot.c`), which rewrites MBR p2 to the end of the card, asks the kernel to resize the partition (`BLKPG_RESIZE_PARTITION`) and grows the mounted ext4 filesystem online with the bundled Alpine `resize2fs` (1.47.4 + `libext2fs`/`libe2p`/`libcom_err`), so `/` uses all free space on any card >= the 256 MiB image. The self-contained ramdisk `img-out/boot.img` remains for `fastboot boot` tests; systemd could be added later on the persistent ext4 `/`.

The project is currently focused on:

- Linux kernel preparation for the Lumia 550.
- Bootloader compatibility.
- Device tree integration.
- Minimal root filesystem setup.
- Boot image generation.
- Bringing up the remaining hardware (Bluetooth, modem, audio, sensors, storage) and a real MDSS/DSI panel driver.
- Certainly futur [Nura (PostmarketOS)](https://nura.eco/), [cheip OS](https://github.com/cheipstudio-cmyk/cheip-os) and [Nuxel](https://github.com/illdynamics/nuxel) support.

On physical hardware, the BootShim -> LK -> fastboot chain, the framebuffer relocation, the kernel boot to userspace, the panel display/console, the USB gadget (RNDIS), the telnet shell and the microSD card boot (including the first-boot `growroot` expansion of `/` to the whole card) are validated, Wi-Fi (the WCN3610 on the WCNSS subsystem) associates with a WPA2 network, gets a DHCP lease and reaches the internet with the phone's own stock firmware, and the Synaptics touchscreen (RMI4 over I2C5) produces multitouch events. The remaining drivers (Bluetooth, modem, audio, sensors, storage) and a native Linux panel driver are not yet up.

## Contributions

You can fork the repo and open a pull request

## Disclaimer

This project is an independent community development effort.

Microsoft Lumia and Windows are trademarks of their respective owners. This project is not affiliated with, endorsed by, or supported by Microsoft.

Installing this modifies the bootloader and storage of your device and can brick it. Back up your phone and the full eMMC before trying anything. Use of the provided files and scripts is entirely at your own risk: I am not responsible for bricked or damaged devices.

## Credits
* [ERMProject](https://github.com/ermproject) for [linux kernel](https://github.com/ermproject/msm8909-linux) and [lk2nd](https://github.com/ermproject/msm8909-lk2nd)
* [imbushuo](https://github.com/imbushuo) for [boot-shim](https://github.com/imbushuo/boot-shim)

## License

This project is licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**.

See [LICENSE](LICENSE) for details.
