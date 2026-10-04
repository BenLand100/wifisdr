#!/bin/bash
# ==============================================================================
# WiFiSDR Buildroot Automated Build Script for MicroZed (Zynq-7000)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
BUILDROOT_DIR="${BUILD_DIR}/buildroot"
OUTPUT_DIR="${ROOT_DIR}/outputs"
BUILDROOT_OUT="${OUTPUT_DIR}/buildroot"

BUILDROOT_REPO="https://github.com/buildroot/buildroot.git"
BUILDROOT_TAG="2024.02.x"

echo "======================================================================"
echo " WiFiSDR MicroZed Buildroot Generator"
echo "======================================================================"
echo " Root directory:       ${ROOT_DIR}"
echo " Build directory:      ${BUILDROOT_DIR}"
echo " Output directory:     ${BUILDROOT_OUT}"
echo "======================================================================"

mkdir -p "${BUILD_DIR}"
mkdir -p "${BUILDROOT_OUT}/bin"
mkdir -p "${OUTPUT_DIR}"

# 1. Clone or update Buildroot
if [ ! -d "${BUILDROOT_DIR}/.git" ]; then
    echo "[1/6] Cloning Buildroot (${BUILDROOT_TAG})..."
    git clone --depth 1 -b "${BUILDROOT_TAG}" "${BUILDROOT_REPO}" "${BUILDROOT_DIR}"
else
    echo "[1/6] Buildroot source already exists in ${BUILDROOT_DIR}"
fi

cd "${BUILDROOT_DIR}"

# Patch host-tar for compatibility with modern host libacl >= 2.3.2
sed -i 's|HOST_TAR_CONF_OPTS = --without-selinux.*|HOST_TAR_CONF_OPTS = --without-selinux --without-posix-acls --without-xattrs|' "${BUILDROOT_DIR}/package/tar/tar.mk" || true

# Force GNU C17 and -fno-char8_t on modern host compilers (GCC 15/16 default to C23/C++23)
sed -i 's|HOST_CFLAGS   ?= -O2.*|HOST_CFLAGS   ?= -O2 -std=gnu17|' "${BUILDROOT_DIR}/package/Makefile.in" || true
sed -i 's|HOST_CXXFLAGS += \$(HOST_CFLAGS)|HOST_CXXFLAGS ?= -O2 -fno-char8_t\nHOST_CXXFLAGS += \$(HOST_CPPFLAGS)|' "${BUILDROOT_DIR}/package/Makefile.in" || true
sed -i 's|MAKEINFO=missing|MAKEINFO=missing \\\n\tCXXFLAGS_FOR_BUILD="\$(HOST_CXXFLAGS)"|' "${BUILDROOT_DIR}/package/gcc/gcc.mk" || true

# 2. Apply MicroZed baseline configuration
echo "[2/6] Loading zynq_microzed_defconfig..."
make zynq_microzed_defconfig

# 3. Apply WiFiSDR Customizations to Buildroot .config
echo "[3/6] Applying WiFiSDR configuration fragments..."

cat >> .config << 'EOF'
# WiFiSDR Custom System Configuration
BR2_ROOTFS_DEVICE_CREATION_DYNAMIC_EUDEV=y
BR2_PACKAGE_DROPBEAR=y
BR2_PACKAGE_DROPBEAR_DISABLE_REVERSEDNS=y
BR2_TARGET_GENERIC_ROOT_PASSWD="root"
BR2_TARGET_GENERIC_HOSTNAME="wifisdr-microzed"
BR2_TARGET_GENERIC_ISSUE="Welcome to WiFiSDR (MicroZed Zynq-7000)\n"

# Enable Linux Kernel UIO and CMA drivers for 80 MSPS DMA Ring
BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES="$(BR2_EXTERNAL)/wifisdr_kconfig.frag"
EOF

# Create Linux Kernel config fragment
cat > "${BUILD_DIR}/wifisdr_kconfig.frag" << 'EOF'
CONFIG_UIO=y
CONFIG_UIO_PDRV_GENIRQ=y
CONFIG_CMA=y
CONFIG_DMA_CMA=y
CONFIG_CMA_SIZE_MBYTES=256
CONFIG_ARM_ERRATA_764369=y
CONFIG_CPU_FREQ=y
CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y
CONFIG_CPU_FREQ_GOV_PERFORMANCE=y
EOF

sed -i "s|.*BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES.*|BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES=\"${BUILD_DIR}/wifisdr_kconfig.frag\"|" .config

# Refresh .config dependencies
make olddefconfig

# 4. Build complete Linux image and cross-compiler
echo "[4/6] Compiling Buildroot OS (Kernel, Toolchain, RootFS)..."
make -j"$(nproc)"

# 5. Cross-compile WiFiSDR Host Tools with generated ARM toolchain
echo "[5/6] Cross-compiling WiFiSDR host tools for ARM Cortex-A9..."
CROSS_CC=$(find "${BUILDROOT_DIR}/output/host/bin" -name "*linux*gcc" -type l -o -name "*linux*gcc" -type f | head -n 1)

if [ -n "${CROSS_CC}" ] && [ -x "${CROSS_CC}" ]; then
    echo "  Using cross-compiler: ${CROSS_CC}"
    make -C "${ROOT_DIR}/host" clean
    make -C "${ROOT_DIR}/host" CC="${CROSS_CC}" all
    cp "${ROOT_DIR}/host/bin/"* "${BUILDROOT_OUT}/bin/"
else
    echo "  Warning: Buildroot cross-compiler not found, using native build."
    make -C "${ROOT_DIR}/host" clean
    make -C "${ROOT_DIR}/host" all
    cp "${ROOT_DIR}/host/bin/"* "${BUILDROOT_OUT}/bin/"
fi

# 6. Collect Output Artifacts
echo "[6/6] Collecting output images into ${BUILDROOT_OUT}..."

IMAGES_DIR="${BUILDROOT_DIR}/output/images"
[ -f "${IMAGES_DIR}/uImage" ] && cp "${IMAGES_DIR}/uImage" "${BUILDROOT_OUT}/"
[ -f "${IMAGES_DIR}/rootfs.tar" ] && cp "${IMAGES_DIR}/rootfs.tar" "${BUILDROOT_OUT}/"
[ -f "${IMAGES_DIR}/u-boot.elf" ] && cp "${IMAGES_DIR}/u-boot.elf" "${BUILDROOT_OUT}/"
[ -f "${IMAGES_DIR}/u-boot.img" ] && cp "${IMAGES_DIR}/u-boot.img" "${BUILDROOT_OUT}/"

# Copy and merge WiFiSDR device tree overlay
DTB_FILE=$(find "${IMAGES_DIR}" -name "*.dtb" | head -n 1)
if [ -n "${DTB_FILE}" ]; then
    echo "  Merging WiFiSDR DMA & UIO nodes into device tree blob..."
    dtc -I dtb -O dts "${DTB_FILE}" -o "${BUILD_DIR}/base_tree.dts"
    GIC_PHANDLE=$(grep -A 5 "arm,cortex-a9-gic" "${BUILD_DIR}/base_tree.dts" | grep "phandle =" | head -n 1 | sed -E 's/.*<([^>]+)>.*/\1/')
    GIC_PHANDLE="${GIC_PHANDLE:-0x04}"

    cat >> "${BUILD_DIR}/base_tree.dts" << EOF

/ {
    chosen {
        bootargs = "console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait uio_pdrv_genirq.of_id=generic-uio";
    };

    reserved-memory {
        #address-cells = <1>;
        #size-cells = <1>;
        ranges;

        dma_reserved: buffer@30000000 {
            compatible = "shared-dma-pool";
            no-map;
            reg = <0x30000000 0x10000000>;
        };
    };

    wifisdr_ctrl: wifisdr_ctrl@43c00000 {
        compatible = "generic-uio";
        reg = <0x43c00000 0x10000>;
        status = "okay";
    };

    wifisdr_dma: dma@40400000 {
        compatible = "generic-uio";
        reg = <0x40400000 0x10000>;
        interrupt-parent = <${GIC_PHANDLE}>;
        interrupts = <0 29 4>;
        status = "okay";
    };
};

&{/axi/ethernet@e000b000} {
    local-mac-address = [00 0a 35 a0 f2 b8];
};
EOF
    dtc -I dts -O dtb "${BUILD_DIR}/base_tree.dts" -o "${BUILDROOT_OUT}/devicetree.dtb"
    cp "${BUILDROOT_OUT}/devicetree.dtb" "${BUILDROOT_OUT}/zynq-microzed.dtb"
    cp "${BUILDROOT_OUT}/devicetree.dtb" "${BUILDROOT_OUT}/system.dtb"
    echo "  Device tree successfully generated: ${BUILDROOT_OUT}/devicetree.dtb"
fi

# Copy SPL/FSBL boot.bin from buildroot
if [ -f "${IMAGES_DIR}/boot.bin" ]; then
    cp "${IMAGES_DIR}/boot.bin" "${BUILDROOT_OUT}/boot.bin"
    cp "${IMAGES_DIR}/boot.bin" "${OUTPUT_DIR}/BOOT.BIN"
fi
[ -f "${IMAGES_DIR}/extlinux.conf" ] && cp "${IMAGES_DIR}/extlinux.conf" "${BUILDROOT_OUT}/extlinux.conf"

# Generate uEnv.txt for U-Boot environment and automated bitstream loading
cat > "${BUILDROOT_OUT}/uEnv.txt" << 'EOF'
bootargs=console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait uio_pdrv_genirq.of_id=generic-uio
bitstream_image=wifisdr.bit
loadbit_addr=0x2000000
uenvcmd=if fatload mmc 0 ${loadbit_addr} ${bitstream_image}; then echo "Programming FPGA with ${bitstream_image}..."; fpga loadb 0 ${loadbit_addr} ${filesize}; fi
EOF

# Generate boot.scr using mkimage for U-Boot distro_boot
MKIMAGE="${BUILDROOT_DIR}/output/host/bin/mkimage"
if [ -x "${MKIMAGE}" ]; then
    echo "  Generating boot.scr for U-Boot..."
    cat > "${BUILDROOT_OUT}/boot.cmd" << 'EOF'
echo "=========================================================="
echo " WiFiSDR MicroZed Automated Boot"
echo "=========================================================="
setenv bootargs "console=ttyPS0,115200 root=/dev/mmcblk0p2 rw rootwait uio_pdrv_genirq.of_id=generic-uio"

# 1. Program FPGA Bitstream if present
if test -e mmc 0:1 wifisdr.bit; then
    echo "[WiFiSDR] Loading wifisdr.bit into memory..."
    fatload mmc 0:1 0x2000000 wifisdr.bit
    echo "[WiFiSDR] Programming Zynq PL FPGA fabric..."
    fpga loadb 0 0x2000000 ${filesize}
fi

# 2. Load Linux Kernel and Device Tree
echo "[WiFiSDR] Loading Linux kernel (uImage)..."
fatload mmc 0:1 0x3000000 uImage

echo "[WiFiSDR] Loading Device Tree..."
if fatload mmc 0:1 0x2A00000 system.dtb; then
    echo "[WiFiSDR] Loaded system.dtb"
elif fatload mmc 0:1 0x2A00000 devicetree.dtb; then
    echo "[WiFiSDR] Loaded devicetree.dtb"
fi

# 3. Boot Linux
echo "[WiFiSDR] Booting Linux..."
bootm 0x3000000 - 0x2A00000
EOF
    "${MKIMAGE}" -A arm -O linux -T script -C none -a 0 -e 0 -n "WiFiSDR Boot Script" -d "${BUILDROOT_OUT}/boot.cmd" "${BUILDROOT_OUT}/boot.scr"
fi

# Copy u-boot to os/boot if missing
if [ -f "${IMAGES_DIR}/u-boot.elf" ] && [ ! -f "${ROOT_DIR}/os/boot/u-boot.elf" ]; then
    mkdir -p "${ROOT_DIR}/os/boot"
    cp "${IMAGES_DIR}/u-boot.elf" "${ROOT_DIR}/os/boot/u-boot.elf"
fi

# Package BOOT.BIN if FSBL is available
if [ -f "${ROOT_DIR}/os/boot/fsbl.elf" ] && [ -f "${OUTPUT_DIR}/wifisdr.bit" ]; then
    echo "  Packaging BOOT.BIN..."
    "${ROOT_DIR}/os/scripts/package_bootbin.sh" || true
fi

echo ""
echo "======================================================================"
echo " Buildroot Build Completed Successfully!"
echo " Images available in: ${BUILDROOT_OUT}"
ls -la "${BUILDROOT_OUT}"
echo "======================================================================"
echo "You can now run: ./os/scripts/populate_sdcard.sh"
echo "======================================================================"
