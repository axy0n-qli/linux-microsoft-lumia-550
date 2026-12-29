# Linux for Microsoft Lumia 550

An experimental Linux port for the **Microsoft Lumia 550 (microsoft-saimaa)**, based on the Qualcomm Snapdragon 210 (MSM8909) platform.

> [!WARNING]
> **Work in Progress — bootloader chain works, Linux not booted yet**
>
> This project is currently under active development.
>
> - **BootShim works on a physical Lumia 550**: it prints its log on screen and starts LK.
> - **LK works on a physical Lumia 550**: it starts (black screen, no display driver yet) and enumerates over USB as a fastboot device (`fastboot devices` lists it).
> - **Booting Linux itself is not proven yet**: a minimal `microsoft-saimaa` device tree is now provided (framebuffer, eMMC/SD, USB, RPM), but no kernel/rootfs boot has been validated on the phone yet.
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

<kbd>Experimental / bootloader validated, Linux not booted yet</kbd>

Validated on physical hardware:

- BootShim is launched from the Windows BCD reset entry and prints its log.
- LK starts and exposes fastboot over USB (`fastboot devices`).

Not validated yet:

- Booting Linux on the Lumia 550 with the new minimal `microsoft-saimaa` DTB.
- Kernel, display, storage, USB gadget and userspace.

The project is currently focused on:

- Linux kernel preparation for the Lumia 550.
- Bootloader compatibility.
- Device tree integration.
- Minimal root filesystem setup.
- Boot image generation.
- SD card boot support.
- Certainly futur [Nura (PostmarketOS)](https://nura.eco/) and [cheip OS](https://github.com/cheipstudio-cmyk/cheip-os) support.

Only the BootShim -> LK -> fastboot part has been validated on physical hardware. The minimal saimaa DTB and the LK memory-node fix are in place, but the Linux boot itself has not been validated yet.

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
