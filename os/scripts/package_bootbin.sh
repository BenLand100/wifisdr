#!/bin/bash
# ==============================================================================
# Package BOOT.BIN for MicroZed WiFiSDR using Xilinx BootGen
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
OUTPUT_DIR="${ROOT_DIR}/outputs"
BOOT_DIR="${ROOT_DIR}/os/boot"

mkdir -p "${OUTPUT_DIR}"

BITSTREAM="${OUTPUT_DIR}/wifisdr.bit"
BIF_FILE="${BOOT_DIR}/bootgen.bif"
FSBL="${BOOT_DIR}/fsbl.elf"
UBOOT="${BOOT_DIR}/u-boot.elf"
OUT_BOOTBIN="${OUTPUT_DIR}/BOOT.BIN"

echo "=== MicroZed BOOT.BIN Packaging Tool ==="

# Check bitstream
if [ ! -f "${BITSTREAM}" ]; then
    echo "Error: Bitstream ${BITSTREAM} not found!"
    echo "Please build gateware first via: vivado -mode batch -source fpga/tcl/build_bitstream.tcl"
    exit 1
fi

# Check FSBL and U-Boot
if [ ! -f "${FSBL}" ] || [ ! -f "${UBOOT}" ]; then
    echo "Notice: Standard MicroZed bootloader binaries missing in ${BOOT_DIR}:"
    [ ! -f "${FSBL}" ] && echo "  - Missing: ${FSBL}"
    [ ! -f "${UBOOT}" ] && echo "  - Missing: ${UBOOT}"
    echo ""
    echo "You can either:"
    echo "  1. Copy pre-built fsbl.elf and u-boot.elf from the MicroZed BSP into os/boot/"
    echo "  2. Or generate them using Buildroot or PetaLinux (see docs/MICROZED_BOOT_AND_ROOTFS_GUIDE.md)"
    exit 1
fi

# Locate bootgen tool
BOOTGEN=""
if command -v bootgen >/dev/null 2>&1; then
    BOOTGEN="bootgen"
elif [ -f "/opt/vivado/2026.1/Vivado/bin/bootgen" ]; then
    BOOTGEN="/opt/vivado/2026.1/Vivado/bin/bootgen"
elif [ -f "/opt/vivado/2026.1/Vitis/bin/bootgen" ]; then
    BOOTGEN="/opt/vivado/2026.1/Vitis/bin/bootgen"
else
    echo "Error: 'bootgen' utility not found on PATH or under /opt/vivado."
    echo "Please source your Vivado settings64.sh or install bootgen."
    exit 1
fi

echo "Using BootGen: ${BOOTGEN}"
echo "Packaging ${OUT_BOOTBIN}..."
"${BOOTGEN}" -image "${BIF_FILE}" -arch zynq -o "${OUT_BOOTBIN}" -w

echo "Successfully generated: ${OUT_BOOTBIN}"
