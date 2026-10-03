# MicroZed Boot Files & RootFS Deployment Guide

This guide details exactly where to find, download, or build the required **Boot Files (`BOOT.BIN`, Kernel, Device Tree)** and **Linux Root Filesystem (RootFS)** for the Xilinx Zynq-7000 MicroZed.

---

## 1. Overview of Required SD Card Files

The MicroZed boots from a MicroSD card formatted with **two partitions**:

```
MicroSD Card (/dev/sdX)
├── Partition 1: FAT32 (Boot, ~100 MB, Bootable flag)
│   ├── BOOT.BIN          <── [FSBL + outputs/wifisdr.bit + u-boot.elf]
│   ├── devicetree.dtb    <── Compiled from os/devicetree/system-user.dtsi
│   ├── uImage / image.ub <── Linux Kernel for ARMv7-A (Cortex-A9)
│   └── boot.scr / uEnv.txt<─ U-Boot environment script
│
└── Partition 2: ext4 (RootFS, >= 1 GB)
    ├── / (Standard Linux root filesystem)
    ├── /etc/init.d/S90wifisdr  <── From os/scripts/init_wifisdr.sh
    └── /usr/bin/               <── WiFiSDR binaries (wifisdr-ctl, capture, diag, rtl_tcp_server)
```

---

## 2. Option A: Pre-Built Images & BSP (Fastest & Easiest)

If you do not want to compile an entire Linux distribution from scratch, you can use pre-built MicroZed images:

### 1. Avnet Official MicroZed BSP & SD Card Release
Avnet (the creator of MicroZed) maintains pre-built board support packages and ready-to-run SD card images:
* **Avnet GitHub BSP Repository**: [https://github.com/Avnet/bsp](https://github.com/Avnet/bsp)
* **Avnet HDL/Petalinux Releases**: [https://github.com/Avnet/petalinux](https://github.com/Avnet/petalinux)
* **Element14 Community MicroZed Page**:
  Search for *"MicroZed PetaLinux Pre-built SD Card Image"* (available for 7010 and 7020 SOMs).
* **What you get**: Pre-built `fsbl.elf`, `u-boot.elf`, `image.ub`, and `boot.scr`.

### 2. Standard Debian ARMHF RootFS (Plug-and-Play)
For the root filesystem on Partition 2, you can use any standard pre-built Debian or Ubuntu rootfs:
* **Debian Minimal ARMHF Tarball**:
  Download standard Debian Bookworm/Bullseye ARMHF rootfs:
  ```bash
  wget https://rcn-ee.com/rootfs/eewiki/minfs/debian-12.4-minimal-armhf-2024-01-08.tar.xz
  # Extract directly onto Partition 2:
  sudo tar -xvf debian-*-minimal-armhf-*.tar.xz -C /media/$USER/rootfs/
  ```

---

## 3. Option B: Turnkey Mainline Buildroot (Recommended from Source)

Mainline **Buildroot** has native, in-tree support for the MicroZed board via `zynq_microzed_defconfig`. It builds a lightweight, high-performance Linux image (~15 MB total size, boots in under 3 seconds):

```bash
# 1. Clone mainline Buildroot
git clone https://github.com/buildroot/buildroot.git
cd buildroot

# 2. Load the official MicroZed configuration
make zynq_microzed_defconfig

# 3. (Optional) Enable Dropbear SSH and tools via menuconfig
# Target packages -> Networking -> dropbear (selected by default)

# 4. Build complete toolchain, bootloader, kernel, and rootfs (takes ~15 minutes)
make -j$(nproc)
```

### Outputs generated in `buildroot/output/images/`:
* `u-boot.img` & `u-boot.elf`: Second-stage bootloader.
* `uImage`: Linux kernel for Cortex-A9.
* `rootfs.tar`: Minimal Linux rootfs (Busybox + Dropbear SSH).
* `sdcard.img`: Ready-to-flash SD card raw disk image.

---

## 4. Option C: AMD / Xilinx PetaLinux Workflow (Official AMD Method)

If you have **AMD PetaLinux SDK** installed:

```bash
# 1. Create a PetaLinux project matching the Zynq-7000 architecture
petalinux-create -t project --template zynq -n wifisdr_os
cd wifisdr_os

# 2. Import the hardware handoff platform exported by Vivado in Step 5
petalinux-config --get-hw-description=/path/to/wifisdr/outputs/wifisdr.xsa

# 3. Add WiFiSDR device tree customizations (256MB CMA carveout and UIO)
# Copy os/devicetree/system-user.dtsi into project-spec/meta-user/recipes-bsp/device-tree/files/system-user.dtsi

# 4. Build the complete Linux system
petalinux-build

# 5. Package BOOT.BIN combining FSBL, WiFiSDR gateware bitstream, and U-Boot
petalinux-package --boot \
    --fsbl images/linux/zynq_fsbl.elf \
    --fpga /path/to/wifisdr/outputs/wifisdr.bit \
    --u-boot \
    --force
```

---

## 5. Packaging `BOOT.BIN` Using BootGen

Once you have `fsbl.elf` and `u-boot.elf` (from Option A, B, or C) alongside our gateware bitstream (`outputs/wifisdr.bit`):

1. Place `fsbl.elf` and `u-boot.elf` in [`os/boot/`](../os/boot/):
   ```bash
   cp /path/to/fsbl.elf os/boot/fsbl.elf
   cp /path/to/u-boot.elf os/boot/u-boot.elf
   ```
2. Run the packaging script:
   ```bash
   ./os/scripts/package_bootbin.sh
   ```
   This invokes Xilinx `bootgen` using [`os/boot/bootgen.bif`](../os/boot/bootgen.bif) and produces:
   $$\text{outputs/BOOT.BIN}$$

---

## 6. MicroZed Board Jumper Configuration (SD Boot)

Before inserting the SD card and powering on the MicroZed, set the **Boot Mode Jumpers** on the SOM:

| Jumper | Setting | Description |
|---|---|---|
| **JP1** | **1-2** (GND) | Boot Mode Pin MIO[4] = Low |
| **JP2** | **2-3** (3.3V) | Boot Mode Pin MIO[5] = High |
| **JP3** | **2-3** (3.3V) | Boot Mode Pin MIO[3] = High |

*(This jumper configuration `1-2, 2-3, 2-3` selects **SD Card Boot Mode** on the Zynq-7000).*

---

## 7. Flashing the SD Card: Final Assembly

With your MicroSD card mounted on your PC:

1. **Partition 1 (FAT32)**:
   ```bash
   cp outputs/BOOT.BIN /media/$USER/BOOT/
   cp devicetree.dtb /media/$USER/BOOT/
   cp uImage /media/$USER/BOOT/
   cp boot.scr /media/$USER/BOOT/
   ```
2. **Partition 2 (ext4 RootFS)**:
   ```bash
   # Extract your rootfs (Debian, Buildroot, or PetaLinux)
   sudo tar -xvf rootfs.tar -C /media/$USER/rootfs/

   # Copy WiFiSDR host tools
   sudo cp host/bin/* /media/$USER/rootfs/usr/bin/

   # Install the system startup script (runs at boot)
   sudo cp os/scripts/init_wifisdr.sh /media/$USER/rootfs/etc/init.d/S90wifisdr
   sudo chmod +x /media/$USER/rootfs/etc/init.d/S90wifisdr
   ```
3. Eject the SD card, insert it into the MicroZed, connect an Ethernet cable to your router/PC, and power on the board.
4. Access via SSH:
   ```bash
   ssh root@192.168.1.100
   wifisdr-diag
   ```
