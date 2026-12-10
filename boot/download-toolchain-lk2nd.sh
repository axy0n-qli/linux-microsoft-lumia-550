#!/bin/bash
set -e

WORK_DIR="$(pwd)"
TOOLCHAIN_DIR="$WORK_DIR/toolchains"
URL="https://github.com/xpack-dev-tools/arm-none-eabi-gcc-xpack/releases/download/v12.2.1-1.2/xpack-arm-none-eabi-gcc-12.2.1-1.2-linux-x64.tar.gz"
ARCHIVE="/tmp/$(basename "$URL")"

mkdir -p "$TOOLCHAIN_DIR"
wget -P /tmp "$URL"
tar -xf "$ARCHIVE" -C "$TOOLCHAIN_DIR"
