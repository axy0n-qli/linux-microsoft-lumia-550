# Linux for Microsoft Lumia 550

An experimental Linux port for the **Microsoft Lumia 550 (microsoft-saimaa)**, based on the Qualcomm Snapdragon 210 (MSM8909) platform.

> [!WARNING]
> **Work in Progress — bootloader chain works, Linux userspace not booted yet**
>
> This project is currently under active development.
>
> - **BootShim works on a physical Lumia 550**: it prints its log on screen and starts LK.
> - **LK works on a physical Lumia 550**: the UEFI splash/BootShim log stays visible while LK runs, and LK enumerates over USB as a fastboot device (`fastboot devices` lists it).
> - **Kernel entry and early boot are observed, but Linux userspace is not proven yet**: `fastboot oem mdpstat` measured the live UEFI scan-out at `0x80400000`; LK now relocates it to the DTB-reserved `0x83200000` before loading the kernel, and this was validated on hardware (the splash stays visible and diagnostic stripes are rendered). A diagnostic kernel wrote its full multi-colour stripe set on the panel, then the screen went black and the phone left USB; no initramfs/userspace or USB gadget has been observed yet.
> - The kernel, firmware and root filesystem are experimental.
> - There is no guarantee that any component will work as expected.
> - I'm not responsible for bricked devices.
>
> **Do not attempt to use this project as a daily operating system or flash it to your device yet.**

## About

The goal of this project is to bring Linux to the Microsoft Lumia 550, replacing its original Windows-based environment with a Linux-based system.

This repository contains the experimental components and scripts required to prepare a Linux boot image and an SD card image for the device.

The project is still in its early development stages. Hardware support, boot compatibility and system stability are yet to be verified.

## Install
See [INSTALL.md](INSTALL.md)


## Repository structure

For a detailed explanation of the repository layout, see [STRUCTURE.md](STRUCTURE.md).

## Current development status

<kbd>Experimental / bootloader validated, kernel early boot observed, userspace not booted yet</kbd>

Validated on physical hardware:

- BootShim is launched from the Windows BCD reset entry and prints its log.
- LK starts, keeps the UEFI splash/BootShim log visible, and exposes fastboot over USB (`fastboot devices`).
- `fastboot oem mdpstat` confirms the live MDSS scan-out: `MDP_DMA_P_BUF_ADDR=0x80400000`, 720x1280, stride 2880, `DMA_P_CONFIG=0x0418213f`.
- `fastboot oem movefb` and the automatic relocation copy that buffer to `0x83200000` and repoint `MDP_DMA_P_BUF_ADDR`; the boot splash is preserved and diagnostic stripes written by the kernel appear on the panel.
- A diagnostic kernel drew the full multi-colour stripe set (markers 0-24 through `kernel_init_freeable()`), then the screen went black and the phone left USB.

Not validated yet:

- A full Linux boot on the Lumia 550 with the minimal `microsoft-saimaa` DTB (initramfs/userspace, USB gadget, storage).
- A usable display console on hardware: the current `img-out/boot.img` uses the main DTB (`no-map` framebuffer) and the same `zImage` skips the markers that would touch the unmapped framebuffer, allowing `simpledrm`/`fbcon` to bind as tested in QEMU. The next hardware boot of this image still has to confirm it.
- Kernel drivers, touch, Wi-Fi/Bluetooth, modem, audio and sensors.

The project is currently focused on:

- Linux kernel preparation for the Lumia 550.
- Bootloader compatibility.
- Device tree integration.
- Minimal root filesystem setup.
- Boot image generation.
- SD card boot support.
- Certainly futur [Nura (PostmarketOS)](https://nura.eco/) and [cheip OS](https://github.com/cheipstudio-cmyk/cheip-os) support.

Only the BootShim -> LK -> fastboot chain and the kernel's early boot markers are validated on physical hardware; the framebuffer relocation is now also validated, but no userspace boot or display console has been validated yet.

## Contributions

You can fork the repo and open a pull request

## Disclaimer

This project is an independent community development effort.

Microsoft Lumia and Windows are trademarks of their respective owners. This project is not affiliated with, endorsed by, or supported by Microsoft.

Use of the provided files and scripts is entirely at your own risk.

## Credits
* [ERMProject](https://github.com/ermproject) for [linux kernel](https://github.com/ermproject/msm8909-linux) and [lk2nd](https://github.com/ermproject/msm8909-lk2nd)
* [imbushuo](https://github.com/imbushuo) for [boot-shim](https://github.com/imbushuo/boot-shim)

## License

This project is licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**.

See [LICENSE](LICENSE) for details.
