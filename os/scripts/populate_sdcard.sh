#!/bin/bash
# ==============================================================================
# WiFiSDR SD Card Population & Deployment Script for MicroZed
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
OUTPUT_DIR="${ROOT_DIR}/outputs"
BUILDROOT_OUT="${OUTPUT_DIR}/buildroot"

echo "======================================================================"
echo " WiFiSDR MicroSD Card Flasher & Deployment Tool"
echo "======================================================================"

# 1. Resolve BOOT and rootfs mount points
BOOT_MOUNT="${1:-}"
ROOTFS_MOUNT="${2:-}"

autodetect_mount() {
    local candidates=("$@")
    for m in "${candidates[@]}"; do
        if [ -d "${m}" ] && mountpoint -q "${m}" 2>/dev/null; then
            echo "${m}"
            return 0
        elif [ -d "${m}" ]; then
            # Directory exists
            echo "${m}"
            return 0
        fi
    done
    return 1
}

CURRENT_USER="${USER:-$(whoami)}"

if [ -z "${BOOT_MOUNT}" ]; then
    BOOT_CANDIDATES=(
        "/run/media/${CURRENT_USER}/BOOT"
        "/run/media/${CURRENT_USER}/boot"
        "/media/${CURRENT_USER}/BOOT"
        "/media/${CURRENT_USER}/boot"
    )
    BOOT_MOUNT=$(autodetect_mount "${BOOT_CANDIDATES[@]}" || true)
fi

if [ -z "${ROOTFS_MOUNT}" ]; then
    ROOTFS_CANDIDATES=(
        "/run/media/${CURRENT_USER}/rootfs"
        "/run/media/${CURRENT_USER}/ROOTFS"
        "/media/${CURRENT_USER}/rootfs"
        "/media/${CURRENT_USER}/ROOTFS"
    )
    ROOTFS_MOUNT=$(autodetect_mount "${ROOTFS_CANDIDATES[@]}" || true)
fi

if [ -z "${BOOT_MOUNT}" ] || [ -z "${ROOTFS_MOUNT}" ]; then
    echo "Error: Could not autodetect /run/media/${CURRENT_USER}/BOOT and /run/media/${CURRENT_USER}/rootfs (or /media/...)."
    echo ""
    echo "Usage:"
    echo "  $0 <BOOT_MOUNT_PATH> <ROOTFS_MOUNT_PATH>"
    echo ""
    echo "Example:"
    echo "  $0 /run/media/${CURRENT_USER}/BOOT /run/media/${CURRENT_USER}/rootfs"
    echo ""
    echo "Please insert your MicroSD card and ensure both partitions are mounted."
    exit 1
fi

echo "Target Mounts Detected:"
echo "  - BOOT partition (FAT32):  ${BOOT_MOUNT}"
echo "  - ROOTFS partition (ext4): ${ROOTFS_MOUNT}"
echo ""

# 2. Locate Source Artifacts
echo "[1/4] Verifying build artifacts..."

# Check BOOT.BIN
BOOT_BIN=""
if [ -f "${OUTPUT_DIR}/BOOT.BIN" ]; then
    BOOT_BIN="${OUTPUT_DIR}/BOOT.BIN"
elif [ -f "${BUILDROOT_OUT}/BOOT.BIN" ]; then
    BOOT_BIN="${BUILDROOT_OUT}/BOOT.BIN"
elif [ -f "${ROOT_DIR}/os/boot/BOOT.BIN" ]; then
    BOOT_BIN="${ROOT_DIR}/os/boot/BOOT.BIN"
else
    echo "Notice: BOOT.BIN not found in outputs/BOOT.BIN."
    echo "  (You can package it anytime using: ./os/scripts/package_bootbin.sh)"
fi

# Check sudo requirement for rootfs partition
SUDO_CMD=""
if [ "$(id -u)" -ne 0 ] && [ ! -w "${ROOTFS_MOUNT}" ]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO_CMD="sudo"
    else
        echo "Warning: Target ${ROOTFS_MOUNT} is not writable by current user and sudo is unavailable."
    fi
fi

# Check uImage (Kernel)
KERNEL_IMG=""
if [ -f "${BUILDROOT_OUT}/uImage" ]; then
    KERNEL_IMG="${BUILDROOT_OUT}/uImage"
elif [ -f "${OUTPUT_DIR}/uImage" ]; then
    KERNEL_IMG="${OUTPUT_DIR}/uImage"
else
    echo "Error: Linux kernel uImage not found in ${BUILDROOT_OUT}/uImage!"
    echo "Please run ./os/scripts/build_buildroot.sh first."
    exit 1
fi

# Check Device Tree Blob
DTB_IMG=""
if [ -f "${BUILDROOT_OUT}/devicetree.dtb" ]; then
    DTB_IMG="${BUILDROOT_OUT}/devicetree.dtb"
elif [ -f "${BUILDROOT_OUT}/zynq-microzed.dtb" ]; then
    DTB_IMG="${BUILDROOT_OUT}/zynq-microzed.dtb"
elif [ -f "${OUTPUT_DIR}/devicetree.dtb" ]; then
    DTB_IMG="${OUTPUT_DIR}/devicetree.dtb"
else
    echo "Notice: Compiling standalone device tree to devicetree.dtb..."
    if command -v dtc >/dev/null 2>&1 && [ -f "${ROOT_DIR}/os/devicetree/zynq-microzed-wifisdr.dts" ]; then
        dtc -I dts -O dtb -o "${BUILDROOT_OUT}/devicetree.dtb" "${ROOT_DIR}/os/devicetree/zynq-microzed-wifisdr.dts" 2>/dev/null || true
        [ -f "${BUILDROOT_OUT}/devicetree.dtb" ] && DTB_IMG="${BUILDROOT_OUT}/devicetree.dtb"
    fi
fi

# Check RootFS Tarball
ROOTFS_TAR=""
if [ -f "${BUILDROOT_OUT}/rootfs.tar" ]; then
    ROOTFS_TAR="${BUILDROOT_OUT}/rootfs.tar"
elif [ -f "${OUTPUT_DIR}/rootfs.tar" ]; then
    ROOTFS_TAR="${OUTPUT_DIR}/rootfs.tar"
else
    echo "Error: rootfs.tar not found in ${BUILDROOT_OUT}/rootfs.tar!"
    echo "Please run ./os/scripts/build_buildroot.sh first."
    exit 1
fi

# Check u-boot.img (Second stage bootloader)
UBOOT_IMG=""
if [ -f "${BUILDROOT_OUT}/u-boot.img" ]; then
    UBOOT_IMG="${BUILDROOT_OUT}/u-boot.img"
elif [ -f "${BUILD_DIR}/buildroot/output/images/u-boot.img" ]; then
    UBOOT_IMG="${BUILD_DIR}/buildroot/output/images/u-boot.img"
fi

# Locate Host Tools
TOOLS_DIR=""
if [ -d "${BUILDROOT_OUT}/bin" ] && [ -f "${BUILDROOT_OUT}/bin/wifisdr-ctl" ]; then
    TOOLS_DIR="${BUILDROOT_OUT}/bin"
elif [ -d "${ROOT_DIR}/host/bin" ] && [ -f "${ROOT_DIR}/host/bin/wifisdr-ctl" ]; then
    TOOLS_DIR="${ROOT_DIR}/host/bin"
else
    echo "Notice: Compiling host CLI binaries..."
    make -C "${ROOT_DIR}/host" all
    TOOLS_DIR="${ROOT_DIR}/host/bin"
fi

# 3. Populate Partition 1 (FAT32 BOOT)
echo "[2/4] Populating Partition 1 (BOOT) -> ${BOOT_MOUNT}..."

if [ -n "${BOOT_BIN}" ] && [ -f "${BOOT_BIN}" ]; then
    echo "  - Copying BOOT.BIN ($(du -h "${BOOT_BIN}" | cut -f1))..."
    cp -v "${BOOT_BIN}" "${BOOT_MOUNT}/BOOT.BIN"
fi

if [ -n "${UBOOT_IMG}" ] && [ -f "${UBOOT_IMG}" ]; then
    echo "  - Copying u-boot.img ($(du -h "${UBOOT_IMG}" | cut -f1))..."
    cp -v "${UBOOT_IMG}" "${BOOT_MOUNT}/u-boot.img"
fi

echo "  - Copying uImage ($(du -h "${KERNEL_IMG}" | cut -f1))..."
cp -v "${KERNEL_IMG}" "${BOOT_MOUNT}/uImage"

if [ -n "${DTB_IMG}" ] && [ -f "${DTB_IMG}" ]; then
    echo "  - Copying devicetree.dtb & system.dtb ($(du -h "${DTB_IMG}" | cut -f1))..."
    cp -v "${DTB_IMG}" "${BOOT_MOUNT}/devicetree.dtb"
    cp -v "${DTB_IMG}" "${BOOT_MOUNT}/system.dtb"
fi

# Copy FPGA bitstream
BIT_IMG="${OUTPUT_DIR}/wifisdr.bit"
if [ -f "${BIT_IMG}" ]; then
    echo "  - Copying wifisdr.bit ($(du -h "${BIT_IMG}" | cut -f1))..."
    cp -v "${BIT_IMG}" "${BOOT_MOUNT}/wifisdr.bit"
fi

# Copy boot.scr script
BOOT_SCR="${BUILDROOT_OUT}/boot.scr"
if [ -f "${BOOT_SCR}" ]; then
    echo "  - Copying boot.scr & boot.scr.uimg ($(du -h "${BOOT_SCR}" | cut -f1))..."
    cp -v "${BOOT_SCR}" "${BOOT_MOUNT}/boot.scr"
    cp -v "${BOOT_SCR}" "${BOOT_MOUNT}/boot.scr.uimg"
fi

# Copy extlinux.conf
EXTLINUX_CONF="${BUILDROOT_OUT}/extlinux.conf"
if [ -f "${EXTLINUX_CONF}" ]; then
    echo "  - Installing extlinux/extlinux.conf..."
    mkdir -p "${BOOT_MOUNT}/extlinux"
    cp -v "${EXTLINUX_CONF}" "${BOOT_MOUNT}/extlinux/extlinux.conf"
fi

echo "  - Creating uEnv.txt boot configuration..."
cat > "${BOOT_MOUNT}/uEnv.txt" << 'EOF'
bootargs=console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait uio_pdrv_genirq.of_id=generic-uio
ethaddr=00:0a:35:a0:f2:b8
bitstream_image=wifisdr.bit
loadbit_addr=0x2000000
uenvcmd=if fatload mmc 0 ${loadbit_addr} ${bitstream_image}; then echo [WiFiSDR] Programming PL FPGA...; fpga loadb 0 ${loadbit_addr} ${filesize}; fi; echo [WiFiSDR] Loading MicroZed Linux Kernel...; fatload mmc 0 0x3000000 uImage; fatload mmc 0 0x2A00000 devicetree.dtb; bootm 0x3000000 - 0x2A00000
EOF

# 4. Populate Partition 2 (ext4 RootFS)
echo "[3/4] Populating Partition 2 (RootFS) -> ${ROOTFS_MOUNT}..."

# Extract rootfs.tar
echo "  - Extracting rootfs.tar onto ${ROOTFS_MOUNT}..."
${SUDO_CMD} tar -xf "${ROOTFS_TAR}" -C "${ROOTFS_MOUNT}/"

# Install WiFiSDR Host Binaries
echo "  - Installing WiFiSDR host tools into /usr/bin/..."
${SUDO_CMD} mkdir -p "${ROOTFS_MOUNT}/usr/bin"
${SUDO_CMD} cp -v "${TOOLS_DIR}/"* "${ROOTFS_MOUNT}/usr/bin/"
${SUDO_CMD} chmod +x "${ROOTFS_MOUNT}/usr/bin/wifisdr-"* "${ROOTFS_MOUNT}/usr/bin/rtl_tcp_server"

# Install System Startup Script
echo "  - Installing startup script /etc/init.d/S90wifisdr..."
${SUDO_CMD} mkdir -p "${ROOTFS_MOUNT}/etc/init.d"
${SUDO_CMD} cp -v "${ROOT_DIR}/os/scripts/init_wifisdr.sh" "${ROOTFS_MOUNT}/etc/init.d/S90wifisdr"
${SUDO_CMD} chmod +x "${ROOTFS_MOUNT}/etc/init.d/S90wifisdr"

# Ensure Dropbear SSH directory exists if not already present
[ -e "${ROOTFS_MOUNT}/etc/dropbear" ] || [ -L "${ROOTFS_MOUNT}/etc/dropbear" ] || ${SUDO_CMD} mkdir -p "${ROOTFS_MOUNT}/etc/dropbear"

# 5. Flush and Sync Filesystems
echo "[4/4] Synchronizing cached disk buffers to MicroSD card..."
sync

echo ""
echo "======================================================================"
echo " MicroSD Card Population Complete!"
echo "======================================================================"
echo "Partition 1 (BOOT) contents:"
ls -lh "${BOOT_MOUNT}"
echo "----------------------------------------------------------------------"
echo "Partition 2 (RootFS) /usr/bin/ WiFiSDR tools:"
ls -lh "${ROOTFS_MOUNT}/usr/bin/" | grep -E "wifisdr|rtl_tcp"
echo "======================================================================"
echo "You can now safely unmount / eject the MicroSD card:"
echo "  sudo umount ${BOOT_MOUNT}"
echo "  sudo umount ${ROOTFS_MOUNT}"
echo ""
echo "Insert into MicroZed, set jumpers to SD Boot (JP1:1-2, JP2:2-3, JP3:2-3),"
echo "and power on. SSH will be ready at root@192.168.1.100 (password: root)"
echo "======================================================================"
