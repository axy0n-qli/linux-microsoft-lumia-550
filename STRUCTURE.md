# Project Structure

This document describes the directory layout of the **Linux for Microsoft Lumia 550** repository and the purpose of its main components.

> [!WARNING]
> **Work in Progress — kernel + userspace boot, panel display, USB gadget and telnet shell working**
>
> The project is still under development. BootShim + LK are validated on a physical Microsoft Lumia 550 (BootShim log remains visible, LK fastboot enumerated over USB), the live display scanout is relocated from `0x80400000` to `0x83200000` while keeping the splash, and the kernel draws its early stripes and kernel log lines on the panel via `simpledrm`/`fbcon`. The `simple-framebuffer` node claims the MDSS clocks and `MDSS_GDSC` so the display stays alive after Linux's late initcall cleanup (the console remains visible). The kernel boots fully to userspace, the USB gadget (RNDIS, `g_ether`) enumerates and a root telnet shell works. The display still relies on LK's panel/DSI setup; a mainline MDSS/DSI panel driver and the other hardware drivers (touch, Wi-Fi/BT, modem, audio, sensors) are not written yet. Some components may be incomplete, experimental, or subject to change.

## Repository Overview

```text
linux-microsoft-lumia-550/
├── boot/
├── firmware/
├── kernel/
├── rootfs/
├── .gitignore
├── .gitmodules
├── LICENSE
├── README.md
├── STRUCTURE.md
├── INSTALL.md
├── ROOTFS.md
├── build-bootimg.sh
├── make-sd-image.sh
├── unpack-bootimg.sh
└── device.json
```

## Directories

### `boot/`

Contains bootloader-related files and resources used by the project.

- `BootShim.efi` - UEFI application that chain-loads LK from the EFIESP partition (`imbushuo/boot-shim`, `elf-loader-pre3`).
- `lk_s.elf` / `emmc_appsboot.mbn` - LK built for MSM8909 and linked at `0x8FC00000`; the second file is the same ELF under the name BootShim looks for.
- `lk`, `lk.bin` - debug and flat builds, not used by BootShim.
- `build-lk.sh` - rebuilds LK from `msm8909-lk2nd/`, with a configurable `MEMBASE`.
- `msm8909-lk2nd/` - bootloader sources (submodule).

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

Contains the root filesystem used to provide the initial Linux userspace environment.

The current root filesystem is minimal and experimental.

## Main Files

| File | Description |
|---|---|
| `.gitignore` | Specifies files and directories ignored by Git. |
| `.gitmodules` | Defines the repository's Git submodules. |
| `LICENSE` | Project license information. |
| `README.md` | Project overview, status, and general information. |
| `INSTALL.md` | Step-by-step installation: boot image, SD card, BootShim + LK on EFIESP, restore. |
| `STRUCTURE.md` | Documentation of the repository layout. |
| `build-bootimg.sh` | Builds the `boot.img` container LK loads and stages `img-out/efiesp/` (BootShim + LK) for the EFI install. |
| `make-sd-image.sh` | Script for creating a bootable SD card image. |
| `unpack-bootimg.sh` | Script for extracting the contents of a boot image. |

## Build Scripts

### `build-bootimg.sh`

Prepares the experimental `boot.img` that LK loads (kernel + appended DTB + initramfs) and stages the EFIESP payload (`resetphone.efi` = BootShim, `emmc_appsboot.mbn` = LK ELF). BootShim itself does not read `boot.img`; it starts LK, which then boots the image.

The script relies on external tools and device-specific configuration. A suitable device tree is required.

### `make-sd-image.sh`

Creates an SD card image with a partition intended to contain the boot image.

The script supports preparing an image for the project's boot process. Writing an image directly to a physical device can erase existing data.

### `unpack-bootimg.sh`

Extracts the contents of an Android boot image for inspection or further development.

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

**Linux boots to userspace on the Lumia 550, the panel display/console stays up through `simpledrm`/`fbcon` on LK's relocated scan-out (with the MDSS clocks and `MDSS_GDSC` kept on), and the USB gadget (RNDIS) + telnet shell are validated on physical hardware. A mainline MDSS/DSI panel driver and the other hardware components (touch, Wi-Fi/Bluetooth, modem, audio, sensors, storage) are not yet working.**
