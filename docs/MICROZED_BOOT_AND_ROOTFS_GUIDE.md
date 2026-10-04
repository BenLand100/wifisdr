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

We provide an automated script [`os/scripts/build_buildroot.sh`](../os/scripts/build_buildroot.sh) that clones Buildroot, configures `zynq_microzed_defconfig`, enables Dropbear SSH, adds kernel UIO/CMA fragments, compiles the Linux kernel and rootfs, and cross-compiles the WiFiSDR host tools:

```bash
# Run the automated Buildroot build (takes ~15 minutes on a modern PC):
./os/scripts/build_buildroot.sh
```

### What this script builds into `outputs/buildroot/`:
* `uImage`: Linux kernel for Cortex-A9 with UIO and CMA drivers.
* `devicetree.dtb` / `zynq-microzed.dtb`: MicroZed DTB with 256 MiB uncached DMA buffer.
* `rootfs.tar`: Lightweight rootfs (~15 MB, Busybox + Dropbear SSH, root password: `root`).
* `bin/`: Cross-compiled ARMv7 WiFiSDR CLI tools (`wifisdr-ctl`, `wifisdr-capture`, `wifisdr-diag`, `rtl_tcp_server`).
* `u-boot.elf` & `u-boot.img`: U-Boot second-stage bootloader.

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

## 7. Flashing the SD Card: Automated & Manual Assembly

### Automated Flash with `populate_sdcard.sh` (Recommended)

When your MicroSD card is plugged into your PC and mounted at `/run/media/$USER/BOOT` and `/run/media/$USER/rootfs` (or `/media/$USER/...`), run:

```bash
./os/scripts/populate_sdcard.sh
```

You can also specify custom mount points:
```bash
./os/scripts/populate_sdcard.sh /run/media/$USER/BOOT /run/media/$USER/rootfs
```

The script will automatically:
1. Verify partition structure and mount permissions.
2. Package `BOOT.BIN` (using BootGen if needed) and copy it to the `BOOT` partition along with `uImage`, `devicetree.dtb`, and `uEnv.txt`.
3. Extract `rootfs.tar` onto the `rootfs` partition.
4. Install WiFiSDR host tools (`wifisdr-ctl`, `wifisdr-capture`, `wifisdr-diag`, `rtl_tcp_server`) into `/usr/bin/`.
5. Install and enable the boot startup service `/etc/init.d/S90wifisdr`.
6. Run `sync` and provide safe ejection instructions.

---

### Manual Flash (Alternative)

If populating manually:

1. **Partition 1 (FAT32 BOOT)**:
   ```bash
   cp outputs/BOOT.BIN /run/media/$USER/BOOT/
   cp outputs/buildroot/system.dtb /run/media/$USER/BOOT/
   cp outputs/buildroot/devicetree.dtb /run/media/$USER/BOOT/
   cp outputs/buildroot/uImage /run/media/$USER/BOOT/
   cp outputs/buildroot/boot.scr /run/media/$USER/BOOT/
   cp outputs/buildroot/boot.scr /run/media/$USER/BOOT/boot.scr.uimg
   cp outputs/wifisdr.bit /run/media/$USER/BOOT/
   ```
2. **Partition 2 (ext4 RootFS)**:
   ```bash
   # Extract your rootfs (Debian, Buildroot, or PetaLinux)
   sudo tar -xvf outputs/buildroot/rootfs.tar -C /run/media/$USER/rootfs/

   # Copy WiFiSDR host tools
   sudo cp outputs/buildroot/bin/* /run/media/$USER/rootfs/usr/bin/

   # Install the system startup script (runs at boot)
   sudo cp os/scripts/init_wifisdr.sh /run/media/$USER/rootfs/etc/init.d/S90wifisdr
   sudo chmod +x /run/media/$USER/rootfs/etc/init.d/S90wifisdr
   sync
   ```
3. Eject the SD card:
   ```bash
   sudo umount /run/media/$USER/BOOT
   sudo umount /run/media/$USER/rootfs
   ```
4. Insert into MicroZed, connect an Ethernet cable to your router/PC, and power on the board.
5. Access via SSH:
   ```bash
   ssh -o IgnoreUnknown=WarnWeakCrypto -o WarnWeakCrypto=no root@<microzed_ip>
   wifisdr-diag
   ```

---

## 8. Fixed Hardware MAC Address Configuration
The MicroZed SOM does not feature an onboard MAC EEPROM; modern U-Boot 2023.01 defaults to generating a random MAC address on boot unless explicitly configured.
WiFiSDR configures a persistent fixed MAC address:
* **MAC Address**: `00:0a:35:a0:f2:b8` (Xilinx OUI `00:0a:35`, Board ID `a0:f2:b8`)
* **U-Boot Distro Script (`outputs/buildroot/boot.cmd` -> `boot.scr`)**:
  ```sh
  if test -z "${ethaddr}"; then
      setenv ethaddr 00:0a:35:a0:f2:b8
  fi
  ```
* **Device Tree Blob (`devicetree.dtb` / `system.dtb`)**:
  ```dts
  &{/axi/ethernet@e000b000} {
      local-mac-address = [00 0a 35 a0 f2 b8];
  };
  ```
* **U-Boot Environment (`uEnv.txt`)**:
  ```ini
  ethaddr=00:0a:35:a0:f2:b8
  ```

