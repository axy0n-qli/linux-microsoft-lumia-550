# Linux for Microsoft Lumia 550

An experimental Linux port for the **Microsoft Lumia 550 (microsoft-saimaa)**, based on the Qualcomm Snapdragon 210 (MSM8909) platform.

> [!WARNING]
> **Work in Progress — Not Tested**
>
> This project is currently under active development.
>
> - The current implementation has **not been tested on a physical Lumia 550**.
> - Booting Linux on the device has not yet been verified.
> - The kernel, firmware and root filesystem are experimental.
> - There is no guarantee that any component will work as expected.
> - I'm not responsable for briked device.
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

<kbd>Experimental / Untested</kbd>

The project is currently focused on:

- Linux kernel preparation for the Lumia 550.
- Bootloader compatibility.
- Device tree integration.
- Minimal root filesystem setup.
- Boot image generation.
- SD card boot support.
- Certainly futur [Nura (PostmarketOS)](https://nura.eco/) and [cheip OS](https://github.com/cheipstudio-cmyk/cheip-os) support.

None of these components have been validated through a successful boot on physical hardware.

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
