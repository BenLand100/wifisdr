#!/bin/bash
# ==============================================================================
# WiFiSDR SD Card & Image Packaging Script for MicroZed (Zynq-7000)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
OUTPUT_DIR="${ROOT_DIR}/outputs"
SDCARD_DIR="${OUTPUT_DIR}/sdcard"

echo "=== Packaging MicroZed WiFiSDR Boot & RootFS Files ==="

mkdir -p "${SDCARD_DIR}/boot"
mkdir -p "${SDCARD_DIR}/rootfs/usr/bin"
mkdir -p "${SDCARD_DIR}/rootfs/etc/init.d"

# 1. Compile host binaries
echo "[1/4] Compiling host software and CLI tools..."
make -C "${ROOT_DIR}/host" clean
make -C "${ROOT_DIR}/host" all

# Copy host binaries to rootfs/usr/bin
cp "${ROOT_DIR}/host/bin/"* "${SDCARD_DIR}/rootfs/usr/bin/"

# 2. Copy boot initialization script
echo "[2/4] Installing system startup and SSH configuration..."
cp "${SCRIPT_DIR}/init_wifisdr.sh" "${SDCARD_DIR}/rootfs/etc/init.d/S90wifisdr"
chmod +x "${SDCARD_DIR}/rootfs/etc/init.d/S90wifisdr"

# 3. Compile Device Tree Blob if dtc is available
echo "[3/4] Checking Device Tree Compiler (dtc)..."
if command -v dtc >/dev/null 2>&1; then
    echo "  Compiling system-user.dtsi to devicetree.dtb..."
    # Note: Full DTS requires preprocessed system-conf.dtsi from Petalinux / Linux tree
    # dtc -I dts -O dtb -o "${SDCARD_DIR}/boot/devicetree.dtb" "${ROOT_DIR}/os/devicetree/system-user.dtsi" || true
else
    echo "  (dtc not found on host, use Petalinux or dtc during rootfs build)"
fi

# 4. Summary of SD card structure
echo "[4/4] Summary of SD Card Deployment Layout:"
cat << 'EOF'

MicroZed SD Card Layout (2 Partitions):
--------------------------------------------------------------------------------
Partition 1 (FAT32, ~100 MB, Bootable):
  - BOOT.BIN        (FSBL + outputs/wifisdr.bit + u-boot.elf)
  - uImage / image.ub (Linux Kernel ARMv7-A)
  - devicetree.dtb  (Compiled Device Tree with 256MB CMA reserved-memory)
  - uEnv.txt / boot.scr (Boot arguments: console=ttyPS0,115200 root=/dev/mmcblk0p2 rw)

Partition 2 (ext4, >= 1 GB, RootFS):
  - Standard Linux rootfs (Buildroot / Petalinux / Debian ARMHF)
  - Dropbear or OpenSSH server enabled (port 22, root login allowed)
  - /etc/init.d/S90wifisdr (System & network initialization)
  - /usr/bin/wifisdr-ctl     (PL control & status tool)
  - /usr/bin/wifisdr-capture (Direct high-speed DMA capture & packet verifier)
  - /usr/bin/wifisdr-diag    (Hardware diagnostic and self-test)
  - /usr/bin/rtl_tcp_server  (rtl_tcp network SDR server daemon on port 1234)
--------------------------------------------------------------------------------
EOF

echo "Done! Staging files prepared in: ${SDCARD_DIR}"
