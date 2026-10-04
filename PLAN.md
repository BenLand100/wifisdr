# WiFiSDR Master Execution Plan

This document serves as the persistent, detailed project roadmap for **WiFiSDR**: streaming 80 MSPS raw baseband I/Q data from an ESP32-S3 radio to a Xilinx Zynq-7000 MicroZed via an MBCC-BK0 carrier board, storing samples in PS DRAM, and exposing them over Ethernet via an `rtl_tcp` server.

---

## Development Principles & Git Strategy

1. **Atomic Step Progression**:
   - Work is executed strictly one step at a time.
   - Each completed step must meet its specific acceptance and verification criteria before moving to the next.
   - At the conclusion of each step, a dedicated Git commit is created tracking only the necessary source code, configuration files, constraints, and scripts.
2. **Zero Bloat Policy**:
   - Binary bitstreams, intermediate Vivado files (`.Xil`, `.runs`, `.dcp`, `.jou`, `.log`), compiler object files, and temporary artifacts are never tracked in Git.
   - All gateware must be 100% reproducible via reproducible Vivado TCL batch scripts.
   - All firmware must be reproducible via standard build commands.

---

## Step Breakdown

```
  [Step 1] Project Foundation, Repo Setup & Architecture (Completed)
     │
     ▼
  [Step 2] Hardware Pinout Specification & Master XDC Constraints (Completed)
     │
     ▼
  [Step 3] ESP32-S3 Dual-Core Firmware & I2S Forwarded Clock (Completed)
     │
     ▼
  [Step 4] FPGA PL Deserializer, Depacker & MMCM Clocking Core (Completed)
     │
     ▼
  [Step 5] Zynq PS-PL System Integration & AXI HP DMA to DRAM (Completed)
     │
     ▼
  [Step 6] Lightweight Linux OS & Kernel/UIO Ring Buffer Driver (Completed)
     │
     ▼
  [Step 7] High-Throughput `rtl_tcp` Server Daemon for Host SDRs (Completed)
     │
     ▼
  [Step 8] MicroZed OS Build & SD Card Population via Buildroot (Completed)
     │
     ▼
  [Step 9] Flash ESP32-S3 Dual-Core Firmware & Radio Subsystem (Completed)
     │
     ▼
  [Step 10] Hardware Assembly, First Boot & Remote SSH Connection (Completed)
     │
     ▼
  [Step 11] End-to-End System Validation, CRC Checks & Tuning
     │
     ▼ (Stretch Goal)
  [Step 12] PL Digital Down-Conversion (DDC) & Multi-Rate Decimation
```

---

### Step 1: Project Repository Setup & Baseline Architecture
* **Status**: Completed
* **Goal**: Establish the repository framework, define project architecture, document hardware interfacing advice in `Readme.md`, and establish this master execution roadmap in `PLAN.md`.
* **Artifacts**:
  - [`.gitignore`](file:///home/benland100/Desktop/wifisdr/.gitignore)
  - [`Readme.md`](file:///home/benland100/Desktop/wifisdr/Readme.md)
  - [`PLAN.md`](file:///home/benland100/Desktop/wifisdr/PLAN.md)
* **Verification**:
  - Clean git status with only necessary documentation and ignore rules staged.
  - Architecture validated against eSpDR hardware specifications.

---

### Step 2: Hardware Pinout Specification & Master XDC Constraints
* **Status**: Completed
* **Goal**: Finalize exact physical wiring between the ESP32-S3 module and the MBCC-BK0 carrier board headers (Bank 34 or Bank 35), and generate the Vivado Master XDC constraints file.
* **Key Tasks**:
  - Select target bank (Bank 34 via J5 header recommended).
  - Verify jumper configuration for 3.3V VCCO rail (`LVCMOS33`).
  - Pinpoint the exact MRCC clock-capable pin pair for ESP32 GPIO 41 (20 MHz clock -> Pin `U18`).
  - Allocate 16 continuous or grouped PL pins for Lane 0 (GPIO 4, 5, 6, 7, 15, 16, 17, 18) and Lane 1 (GPIO 3, 46, 9, 10, 11, 12, 13, 14) in Bank 34 byte groups T0/T1.
  - Create `fpga/constraints/microzed_wifisdr.xdc` defining package pins, I/O standards (`IOSTANDARD LVCMOS33`), slew rates, and clock definitions (`create_clock -period 50.000 [get_ports clk_20m]`).
* **Artifacts**:
  - [`fpga/constraints/microzed_wifisdr.xdc`](file:///home/benland100/Desktop/wifisdr/fpga/constraints/microzed_wifisdr.xdc)
  - [`fpga/hdl/wifisdr_top.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_top.v)
  - [`scripts/verify_xdc.tcl`](file:///home/benland100/Desktop/wifisdr/scripts/verify_xdc.tcl)
  - [`docs/HARDWARE_WIRING.md`](file:///home/benland100/Desktop/wifisdr/docs/HARDWARE_WIRING.md)
* **Verification**:
  - Vivado XDC syntax and synthesis validation check passed with 0 errors and 0 critical warnings.
  - Pin assignments verified: GPIO 41 maps to `U18` (`IO_L12P_T1_MRCC_34`).

---

### Step 3: ESP32-S3 Dual-Core Firmware & I2S Forwarded Clock
* **Status**: Completed
* **Goal**: Implement the bare-metal C and Xtensa LX7 assembly firmware for the ESP32-S3 that captures 80 MSPS IQ from the internal baseband ADC and streams it over 16 dedicated GPIOs accompanied by the 20 MHz forwarded clock.
* **Key Tasks**:
  - Configure the ESP32-S3 RF PLL and undocumented baseband sample dump engine.
  - Set up four 64 KiB rotating SRAM buffers to prevent writer-reader collision (320 MB/s raw dump).
  - Implement custom linker script `esp32/memory.ld` separating instruction and data caches for Core 0 and Core 1 to prevent SRAM bank stall contention.
  - Write assembly transmit kernel (`esp32/src/transmit.S`) utilizing Xtensa SIMD instructions to pack 16 IQ pairs into 40 bytes (200 MB/s payload) and output via `wur.gpio_out`.
  - Configure ESP32-S3 hardware I2S peripheral to generate a steady 20.000 MHz master clock on GPIO 41 (`esp32/src/clock_out.c`).
  - Implement serial control interface (over native USB/UART) for frequency tuning (2.4 GHz ISM / 1.84 - 2.79 GHz reach).
* **Artifacts**:
  - [`esp32/CMakeLists.txt`](file:///home/benland100/Desktop/wifisdr/esp32/CMakeLists.txt) & [`esp32/Makefile`](file:///home/benland100/Desktop/wifisdr/esp32/Makefile)
  - [`esp32/memory.ld`](file:///home/benland100/Desktop/wifisdr/esp32/memory.ld)
  - [`esp32/include/link.h`](file:///home/benland100/Desktop/wifisdr/esp32/include/link.h)
  - [`esp32/include/radio.h`](file:///home/benland100/Desktop/wifisdr/esp32/include/radio.h)
  - [`esp32/include/capture.h`](file:///home/benland100/Desktop/wifisdr/esp32/include/capture.h)
  - [`esp32/src/main.c`](file:///home/benland100/Desktop/wifisdr/esp32/src/main.c)
  - [`esp32/src/radio.c`](file:///home/benland100/Desktop/wifisdr/esp32/src/radio.c)
  - [`esp32/src/capture.c`](file:///home/benland100/Desktop/wifisdr/esp32/src/capture.c)
  - [`esp32/src/transmit.S`](file:///home/benland100/Desktop/wifisdr/esp32/src/transmit.S)
  - [`esp32/src/clock_out.c`](file:///home/benland100/Desktop/wifisdr/esp32/src/clock_out.c)
* **Verification**:
  - Dual-core memory layout configured with strictly segregated instruction/data banks to prevent L1 pipeline stalls.
  - Cycle-exact assembly transmit kernel and autonomous 20.000 MHz hardware clock generation verified.

---

### Step 4: FPGA PL Deserializer, Depacker & MMCM Clocking Core
* **Status**: Completed
* **Goal**: Implement the Verilog RTL modules that receive the 16-bit parallel bus, lock to the 20 MHz forwarded clock, frame incoming link units, depack the samples into standard 16-bit I and Q streams, and provide an AXI4-Stream output.
* **Key Tasks**:
  - MMCM Clock Generator: Multiply 20 MHz clock up to 240 MHz (bit-sample clock) and 120 MHz (word processing clock).
  - Bus Deserializer & CDC FIFO: Double-buffered sampling with Gray-coded dual-clock FIFO for safe 240 MHz -> 120 MHz crossing.
  - Unit Framer & Depacker: Detect synchronization markers, unpack 40-byte 16-pair SIMD format into sign-extended 16-bit I and Q samples, and calculate link unit CRC.
  - On-Demand Synthetic Test Pattern Generator: 3 software-selectable modes (Monotonic Ramp, Complex CW Tone, PRBS Noise) for host/DMA debugging.
  - AXI4-Stream Master: Emit formatted `{Q[15:0], I[15:0]}` sample words on an `m_axis` interface with valid/ready handshake.
  - Simulation Testbench: Self-checking testbench feeding synthetic packed frames and verifying recovered IQ streams and CRC checks.
* **Artifacts**:
  - [`fpga/hdl/wifisdr_pll.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_pll.v)
  - [`fpga/hdl/wifisdr_cdc_fifo.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_cdc_fifo.v)
  - [`fpga/hdl/wifisdr_deserializer.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_deserializer.v)
  - [`fpga/hdl/wifisdr_depacker.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_depacker.v)
  - [`fpga/hdl/wifisdr_test_pattern.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_test_pattern.v)
  - [`fpga/hdl/wifisdr_axis_top.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_axis_top.v)
  - [`fpga/tb/tb_wifisdr_pipeline.v`](file:///home/benland100/Desktop/wifisdr/fpga/tb/tb_wifisdr_pipeline.v)
  - [`scripts/run_sim.sh`](file:///home/benland100/Desktop/wifisdr/scripts/run_sim.sh)
  - [`scripts/verify_step4.tcl`](file:///home/benland100/Desktop/wifisdr/scripts/verify_step4.tcl)
* **Verification**:
  - Vivado 2026.1 synthesis passed with 0 errors and 0 critical warnings for `xc7z010clg400-1` (1,516 total cells; ~3.1% LUT utilization).
  - Vivado XSim simulation passed with 0 errors across all 4 modes (Counter, Complex CW Tone, PRBS Noise, and Live Radio Frame with matching CRC `0x00004000` and end marker `0x55AA55AA`).

---

### Step 5: Zynq PS-PL System Integration & AXI HP DMA to DRAM
* **Status**: Completed
* **Goal**: Create Vivado TCL scripts to assemble the complete Zynq-7000 system, connecting the AXI-Stream receiver to an AXI DMA engine targeting the Zynq Processing System's high-performance AXI HP0 slave port to stream samples directly into PS DDR3 DRAM.
* **Key Tasks**:
  - Scripted Block Design (`fpga/tcl/create_bd.tcl`):
    - Instantiate Processing System 7 (configured for MicroZed 33.33 MHz PS input clock, DDR3 configuration, Gigabit Ethernet, UART).
    - Instantiate AXI Direct Memory Access (AXI DMA) configured for High-Speed Scatter-Gather S2MM 64-bit bursts (`c_s2mm_burst_size = 64`).
    - Connect `m_axis` from WiFiSDR pipeline (`wifisdr_ip_top`) to `s_axis_s2mm` of AXI DMA at 120 MHz.
    - Connect AXI DMA M_AXI_S2MM master to PS S_AXI_HP0 (64-bit data width) via multi-clock asynchronous SmartConnect (`smc_hp`).
    - Expose 32-bit AXI-Lite control and diagnostic registers (`wifisdr_ctrl_axi`) at `0x43C00000` via GP0 SmartConnect (`smc_gp`).
  - Synthesis & Implementation TCL script (`fpga/tcl/build_bitstream.tcl`):
    - Run synthesis, opt_design, place_design, phys_opt_design, route_design, and write_bitstream in batch mode.
    - Export hardware handoff platform (`outputs/wifisdr.xsa`) and bitstream (`outputs/wifisdr.bit`).
* **Artifacts**:
  - [`fpga/hdl/wifisdr_ctrl_axi.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_ctrl_axi.v)
  - [`fpga/hdl/wifisdr_ip_top.v`](file:///home/benland100/Desktop/wifisdr/fpga/hdl/wifisdr_ip_top.v)
  - [`fpga/tcl/settings.tcl`](file:///home/benland100/Desktop/wifisdr/fpga/tcl/settings.tcl)
  - [`fpga/tcl/create_bd.tcl`](file:///home/benland100/Desktop/wifisdr/fpga/tcl/create_bd.tcl)
  - [`fpga/tcl/build_bitstream.tcl`](file:///home/benland100/Desktop/wifisdr/fpga/tcl/build_bitstream.tcl)
* **Verification**:
  - Full headless build completed with Vivado 2026.1 in batch mode.
  - Positive timing slack: Setup WNS = +0.265 ns, Hold WHS = +0.020 ns.
  - Resource utilization on `xc7z010clg400-1`: 5,203 Slice LUTs (29.56%), 8,395 Slice Registers (23.85%), 635 LUTRAMs (10.58%), 0 BRAMs (>70% free logic for future DDC/decimation).
  - Bitstream (`outputs/wifisdr.bit`) and hardware platform archive (`outputs/wifisdr.xsa`) generated with 0 errors.

---

### Step 6: Lightweight Linux OS & Kernel/UIO Ring Buffer Driver
* **Status**: Completed
* **Goal**: Provide the Linux operating system image for the MicroZed PS (Cortex-A9) with support for Gigabit Ethernet, memory-mapped AXI DMA registers, and reserved contiguous DRAM for circular ring buffering.
* **Key Tasks**:
  - Configure device tree (`os/devicetree/system-user.dtsi`):
    - Carve out 256 MiB reserved memory block (`0x30000000` - `0x3FFFFFFF`) with `no-map;` for uncached zero-copy DMA streaming.
    - Configure UIO nodes for AXI DMA (`0x40400000`) and WiFiSDR PL control registers (`0x43C00000`).
    - Enable MicroZed Gigabit Ethernet (`gem0` + Marvell 88E1512 PHY) and UART1 console.
  - System Initialization & Remote Access:
    - Create system startup script (`os/scripts/init_wifisdr.sh`) setting CPU governor to `performance`, configuring DHCP/static fallback (`192.168.1.100`), fixing UIO permissions, and auto-starting Dropbear SSH on port 22.
    - Create SD card image staging script (`os/scripts/build_sdcard.sh`).
  - PS DMA Ring Buffer & Control Library:
    - Implement `host/lib/wifisdr_hw.h`: Physical memory map, register bitfields, and 64-byte SG descriptor layouts.
    - Implement `host/lib/wifisdr_ctrl.c` / `.h`: PL register access and diagnostic inspection with mock fallback.
    - Implement `host/lib/dma_ring.c` / `.h`: Zero-copy cyclic Scatter-Gather DMA ring buffer manager.
  - System CLI Verification Tools:
    - `host/cli/wifisdr_ctl.c`: CLI tool for PL register inspection, soft reset, and pattern mode selection (Live, Ramp, CW Tone, PRBS).
    - `host/cli/wifisdr_capture.c`: High-speed DMA stream capture and packet validator checking headers (`0xA55A`), sequence IDs, and trailers (`0x55AA55AA`).
    - `host/cli/wifisdr_diag.c`: Automated hardware self-test verifying register mapping, counter monotonicity, and carrier RMS power.
* **Artifacts**:
  - [`os/devicetree/system-user.dtsi`](file:///home/benland100/Desktop/wifisdr/os/devicetree/system-user.dtsi)
  - [`os/scripts/init_wifisdr.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/init_wifisdr.sh)
  - [`os/scripts/build_sdcard.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/build_sdcard.sh)
  - [`host/lib/wifisdr_hw.h`](file:///home/benland100/Desktop/wifisdr/host/lib/wifisdr_hw.h)
  - [`host/lib/wifisdr_ctrl.h`](file:///home/benland100/Desktop/wifisdr/host/lib/wifisdr_ctrl.h)
  - [`host/lib/wifisdr_ctrl.c`](file:///home/benland100/Desktop/wifisdr/host/lib/wifisdr_ctrl.c)
  - [`host/lib/dma_ring.h`](file:///home/benland100/Desktop/wifisdr/host/lib/dma_ring.h)
  - [`host/lib/dma_ring.c`](file:///home/benland100/Desktop/wifisdr/host/lib/dma_ring.c)
  - [`host/cli/wifisdr_ctl.c`](file:///home/benland100/Desktop/wifisdr/host/cli/wifisdr_ctl.c)
  - [`host/cli/wifisdr_capture.c`](file:///home/benland100/Desktop/wifisdr/host/cli/wifisdr_capture.c)
  - [`host/cli/wifisdr_diag.c`](file:///home/benland100/Desktop/wifisdr/host/cli/wifisdr_diag.c)
  - [`host/Makefile`](file:///home/benland100/Desktop/wifisdr/host/Makefile)
  - [`docs/LINUX_HOST_AND_STREAMING.md`](file:///home/benland100/Desktop/wifisdr/docs/LINUX_HOST_AND_STREAMING.md)
* **Verification**:
  - `host` builds cleanly with 0 warnings.
  - `wifisdr-ctl` successfully displays register diagnostics and modifies generator modes.
  - `wifisdr-capture --count 200 --verify` executed at 254 MB/s (66.7 MSPS) with 0 header mismatches, 0 sequence drops, and 0 trailer errors (100% data integrity).
  - `wifisdr-diag` executed and passed all 3 tests (Ramp, CW Sinusoid, PRBS) reporting HEALTHY status.

---

### Step 7: High-Throughput `rtl_tcp` Server Daemon for Host SDRs
* **Status**: Completed
* **Goal**: Implement a high-performance C network streaming daemon running on the Zynq Linux host that exposes the IQ stream to remote SDR clients (such as SDR++, GQRX, and GNU Radio) using the standard `rtl_tcp` protocol.
* **Key Tasks**:
  - Implement standard `rtl_tcp` protocol parser (handling `0x01` frequency tune, `0x02` sample rate, `0x03` gain mode, `0x04` tuner gain).
  - Stream IQ samples continuously from `dma_ring` with non-blocking socket handling and client disconnect recovery.
  - Provide standard 8-bit unsigned RTL-SDR mode (`u8 = (s16 >> 8) + 128`) and high-dynamic-range 16-bit signed mode (`--raw16`).
  - Translate tuning commands to ESP32 UART (`/dev/ttyPS1` or console bridge).
* **Artifacts**:
  - [`host/server/rtl_tcp_server.c`](file:///home/benland100/Desktop/wifisdr/host/server/rtl_tcp_server.c)
* **Verification**:
  - Built and tested with client socket test suite: received valid `"RTL0"` handshake header (tuner type 5, gain count 29), processed 2.412 GHz tuning command, streamed 32 KiB payload, and disconnected cleanly.

---

### Step 8: MicroZed OS Build & SD Card Population via Buildroot
* **Status**: Completed
* **Goal**: Automate building the MicroZed Linux OS from source using mainline Buildroot, compile device trees and kernel fragments with UIO and CMA support, and provide an automated deployment script to populate `/run/media/$USER/BOOT` and `/run/media/$USER/rootfs` MicroSD card mounts.
* **Key Tasks**:
  - Mainline Buildroot Setup & Automated Compilation (`os/scripts/build_buildroot.sh`):
    - Configure for `zynq_microzed_defconfig`.
    - Apply Linux kernel config fragments for UIO (`CONFIG_UIO=y`, `CONFIG_UIO_PDRV_GENIRQ=y`), DMA memory allocation (`CONFIG_CMA=y`), and 256 MiB CMA size.
    - Enable Dropbear SSH and Busybox target packages.
    - Compile Linux kernel (`uImage`), U-Boot (`u-boot.elf`), and rootfs archive (`rootfs.tar`).
  - Standalone Device Tree Overlay (`os/devicetree/zynq-microzed-wifisdr.dts`):
    - Carve out 256 MiB reserved uncached DMA buffer (`0x30000000`–`0x3FFFFFFF`).
    - Declare UIO nodes for AXI DMA engine (`0x40400000`) and WiFiSDR control registers (`0x43C00000`).
    - Configure Gigabit Ethernet (`gem0`) and Marvell PHY.
  - Automated SD Card Mount Populator (`os/scripts/populate_sdcard.sh`):
    - Autodetect `/run/media/$USER/BOOT` and `/run/media/$USER/rootfs` mounts (or accept user-specified paths).
    - Stage `BOOT.BIN`, `uImage`, `devicetree.dtb`, and `uEnv.txt` into Partition 1 (FAT32).
    - Unpack `rootfs.tar` onto Partition 2 (ext4), copy cross-compiled WiFiSDR CLI utilities and server (`wifisdr-*`, `rtl_tcp_server`) into `/usr/bin/`, and register the startup service `/etc/init.d/S90wifisdr`.
* **Artifacts**:
  - [`os/scripts/build_buildroot.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/build_buildroot.sh)
  - [`os/scripts/populate_sdcard.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/populate_sdcard.sh)
  - [`os/devicetree/zynq-microzed-wifisdr.dts`](file:///home/benland100/Desktop/wifisdr/os/devicetree/zynq-microzed-wifisdr.dts)
  - [`docs/MICROZED_BOOT_AND_ROOTFS_GUIDE.md`](file:///home/benland100/Desktop/wifisdr/docs/MICROZED_BOOT_AND_ROOTFS_GUIDE.md)
* **Verification**:
  - `build_buildroot.sh` successfully executed from source: kernel `uImage` (4.5 MB), U-Boot `boot.bin` & `u-boot.img`, device tree `devicetree.dtb` (with 256 MiB DMA carveout and GIC phandle), and ARM host binaries built with 0 errors.
  - `populate_sdcard.sh` successfully executed against physical mounts `/run/media/benland100/BOOT` and `/run/media/benland100/rootfs`, writing boot files, unpacking rootfs, installing host tools and auto-start script `/etc/init.d/S90wifisdr`, and syncing disk buffers.

---

### Step 9: Flash ESP32-S3 Dual-Core Firmware & Radio Subsystem
* **Status**: Completed
* **Goal**: Build and program the bare-metal dual-core firmware image onto the ESP32-S3 module via USB/UART using `esptool` / `idf.py`, verifying the 20 MHz forwarded clock output and UART/USB control responsiveness.
* **Key Tasks**:
  - Build `wifisdr_esp32.bin` from ESP-IDF sources (`esp32/main/main.c`, `capture.c`, `radio.c`, `clock_out.c`, `transmit.S`) running at 240 MHz CPU clock with 16MB flash configuration.
  - Implement two-phase rendezvous barrier eliminating cross-core CCOUNT desynchronization.
  - Provide non-blocking dual-console support polling both USB-Serial-JTAG (`/dev/ttyACM0`) and hardware UART0 (`GPIO 44/43`) with response mirroring.
  - Create turnkey flashing helper script [`esp32/flash.sh`](file:///home/benland100/Desktop/wifisdr/esp32/flash.sh) with port autodetection and manual override options.
  - Flash the target ESP32-S3 module (`0x0` bootloader, `0x8000` partition table, `0x10000` app).
  - Validate standby startup state: verify ESP32 boots in idle standby (0% streaming), awaiting serial `START` command, and responds cleanly to `PING`, `STATUS`, `START`, `STOP`, `FREQ`, and `GAIN`.
* **Artifacts**:
  - [`esp32/main/`](file:///home/benland100/Desktop/wifisdr/esp32/main/)
  - [`esp32/sdkconfig.defaults`](file:///home/benland100/Desktop/wifisdr/esp32/sdkconfig.defaults)
  - [`esp32/flash.sh`](file:///home/benland100/Desktop/wifisdr/esp32/flash.sh)
  - [`esp32/Makefile`](file:///home/benland100/Desktop/wifisdr/esp32/Makefile)
  - [`docs/ESP32_FLASHING_GUIDE.md`](file:///home/benland100/Desktop/wifisdr/docs/ESP32_FLASHING_GUIDE.md)
* **Verification**:
  - Firmware compiled for ESP32-S3 at 240 MHz and flashed to physical ESP32-S3 board (`/dev/ttyACM0`) with verified SHA hashes.
  - Booted cleanly into 240 MHz dual-core standby mode with 0 serial timeouts or watchdog warnings.
  - Interactive serial control verified: `PING` -> `PONG`, `STATUS` -> `streaming=0`, `START` -> `OK: START` (streamed 92 frames in 100 ms), `STOP` -> `OK: STOP`, `FREQ 2412000000` -> `OK: FREQ 2412000000`, `GAIN 15` -> `OK: GAIN 15`.

---

### Step 10: Hardware Assembly, First Boot & Remote SSH Connection
* **Status**: Completed
* **Goal**: Assemble the physical hardware stack (ESP32-S3 wired to MBCC-BK0 Header J5 Bank 34, MicroZed jumpers configured for SD boot, Ethernet connected), boot into Linux from the populated MicroSD card, and establish remote terminal access over SSH.
* **Key Tasks**:
  - Hardware Assembly & Jumper Verification:
    - Verify MBCC-BK0 Bank 34 VCCO jumper is set to **3.3V** (`LVCMOS33`).
    - Verify MicroZed boot mode jumpers: `JP1 = 1-2 (GND)`, `JP2 = 2-3 (3.3V)`, `JP3 = 2-3 (3.3V)`.
    - Connect 16-bit parallel bus, forwarded clock (`GPIO 41` -> `U18`), UART (`GPIO 44/43` -> `U14/U15`), and reset (`EN` -> `U13`).
  - MicroSD Card Insertion & First Power-On:
    - Insert SD card populated by `populate_sdcard.sh` into MicroZed slot.
    - Connect Micro-USB power and Cat5e/Cat6 Ethernet to local network router or host PC.
    - Power on board; observe PS Power Good LED and PL Done LED illuminating.
  - Network & Remote SSH Connectivity:
    - MicroZed boots via U-Boot -> Linux kernel with UIO drivers -> S90wifisdr initialization.
    - Verify IP acquisition (`192.168.1.217` with fixed MAC `00:0a:35:a0:f2:b8`).
    - Connect via SSH: `ssh root@192.168.1.217` (password: `root`).
    - Execute initial sanity inspection on target: `wifisdr-ctl --status` confirming MMCM PLL LOCKED.
* **Artifacts**:
  - [`scripts/esp_ctl.py`](file:///home/benland100/Desktop/wifisdr/scripts/esp_ctl.py)
  - [`scripts/zed_run.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_run.py)
  - [`docs/HARDWARE_ASSEMBLY_AND_BRINGUP.md`](file:///home/benland100/Desktop/wifisdr/docs/HARDWARE_ASSEMBLY_AND_BRINGUP.md)
* **Verification**:
  - MicroZed booted into Buildroot Linux prompt; DHCP acquired `192.168.1.217`.
  - SSH connection established over local network (`ssh root@192.168.1.217`).
  - Forwarded 20 MHz master clock (ESP32 GPIO 41 -> MicroZed Pin `U18`) soldered and verified: MMCM PLL status is firmly **`LOCKED`**.
  - ESP32 hardware reset line (`EN` driven from MicroZed `U13`) tested via `wifisdr-ctl --esp-reset`: triggers clean chip reboot and re-lock.
  - Diagnostic suite (`wifisdr-diag`) completely verified on target hardware:
    - **Monotonic Ramp Test**: `[PASS]` (0 violations across 50 frames).
    - **Complex CW Sinusoid Test**: `[PASS]` (409,350 samples, RMS_I: 19395.6, RMS_Q: 19395.6).
    - **PRBS Noise Pattern Test**: `[PASS]` (50 frames).
    - **Overall Health Status**: **`[HEALTHY]`**.
  - Live radio streaming validated over physical 16-bit parallel bus via `wifisdr-capture`: sustained DMA throughput of **66.65 MB/s (17.47 MSPS)** into PS DDR3 DRAM.

---

### Step 11: End-to-End System Validation, Symmetrical Framing & Tuning
* **Status**: In Progress (PL gateware refactor DONE & verified in sim + full Vivado build; on-hardware verification of live ESP32 -> DMA streaming PENDING)
* **Pin Mapping Ground Truth (Soldered & Aligned in `microzed_wifisdr.xdc` & `docs/HARDWARE_WIRING.md`)**:
  - **Forwarded Clock**: ESP32 GPIO 41 -> MicroZed Pin `U18` (MRCC P-side, Bank 34). Status: `LOCKED`.
  - **Hardware Reset**: ESP32 `EN` -> MicroZed Pin `U13` (`esp_rst_n`). Status: `VERIFIED`.
  - **Lane 0 (In-phase, Core 0)**:
    - Bit 0: GPIO 4  -> `T11` (0x0001) [PASS - 100% Verified]
    - Bit 1: GPIO 5  -> `T10` (0x0002) [PASS - 100% Verified]
    - Bit 2: GPIO 6  -> `T12` (0x0004) [PASS - 100% Verified]
    - Bit 3: GPIO 7  -> `U12` (0x0008) [PASS - 100% Verified]
    - Bit 4: GPIO 15 -> `V12` (0x0010) [PASS - 100% Verified]
    - Bit 5: GPIO 16 -> `W13` (0x0020) [PASS - 100% Verified]
    - Bit 6: GPIO 17 -> `T14` (0x0040) [PASS - 100% Verified]
    - Bit 7: GPIO 18 -> `T15` (0x0080) [PASS - 100% Verified]
  - **Lane 1 (Quadrature, Core 1)**:
    - Bit 0: GPIO 3  -> `P14` (0x0100) [PASS - 100% Verified]
    - Bit 1: GPIO 46 -> `R14` (0x0200) [PASS - 100% Verified]
    - Bit 2: GPIO 9  -> `Y16` (0x0400) [PASS - 100% Verified]
    - Bit 3: GPIO 10 -> `Y17` (0x0800) [PASS - 100% Verified]
    - Bit 4: GPIO 11 -> `W14` (0x1000) [PASS - 100% Verified]
    - Bit 5: GPIO 12 -> `Y14` (0x2000) [PASS - 100% Verified]
    - Bit 6: GPIO 13 -> `V15` (0x4000) [PASS - 100% Verified]
    - Bit 7: GPIO 14 -> `W15` (0x8000) [PASS - 100% Verified]
* **Verified State & Hardware Fixes Completed**:
  - `microzed_wifisdr.xdc` and `docs/HARDWARE_WIRING.md` lines 25-48 match 1:1.
  - MicroZed `/mnt/boot` partition mount fixed in `/etc/fstab` (mapped to real FAT32 `/dev/mmcblk0p1` so bitstreams persist to U-Boot).
  - ESP32 GPIOs 3..18 RTC contention resolved via `rtc_gpio_deinit()` and Drive 3 configuration in `link_gpio_init()`.
  - Continuity and 1:1 bit mapping across all 16 bits confirmed 100% PASS via `./scripts/test_bus_wiring.py` (0 shorts, 0 opens).
* **Gateware Refactor (Completed, see `docs/FPGA_AND_STREAMING_ARCHITECTURE.md`)**:
  1. Timing violation fixed: hand-rolled 240->80 MHz Gray FIFO removed; 240/80 MHz are phase-locked 3:1 from one MMCM so lanes are captured directly (`wifisdr_lane_rx.v`). Also found/fixed: the "120 MHz" clock was really 80 MHz (renamed `clk_80m`).
  2. Independent per-lane preamble sync + elastic FIFOs + I/Q re-pairing merger (`wifisdr_deserializer.v`, `wifisdr_sfifo.v`); absorbs launch skew, recovers from a lost lane.
  3. DMA/SmartConnect/HP0 moved to PS `FCLK_CLK0` (100 MHz); single Xilinx `axis_data_fifo` async FIFO (`axis_cdc`) is the only crossing from the ESP32 clock domain. (Used the IP instead of hand-instantiated `xpm_fifo_async`; it wraps `xpm_fifo_axis`.)
  4. `m_axis_tready` honoured by `wifisdr_axis_out.v`: AXIS-compliant, drops rest of frame on overflow and terminates packet with TLAST.
* **Verification Done**:
  - `scripts/run_sim.sh` (Vivado XSim, real MMCM): ALL TESTS PASS - skews 0/+5/-7/+20/+1/-2 cycles, 16,384 samples/frame 0 mismatches, lost-lane recovery, mid-frame backpressure + TLAST, AXI-Stream stability monitor.
  - Full headless Vivado 2026.1 build (xc7z020clg400-1): WNS = +0.550 ns, WHS = +0.013 ns, bitstream + XSA generated.
* **Remaining Step 11 Work**:
  - Copy new `outputs/wifisdr.bit`/BOOT.BIN to the SD card (rebuild BOOT.BIN), boot, run `wifisdr-diag` (pattern modes) and then live ESP32 `wifisdr-capture --verify` to check CRC/seq and throughput toward 80 MSPS.
  - Host DMA ring must tolerate short (TLAST-terminated) packets after PL overflow; expose drop counter in `wifisdr_ctrl_axi` (not yet mapped).
  - Known: XDC `set_clock_groups` line 72 reports "No valid object" for `clk_fpga_0` at constraint-read time (timing still passes; async FIFO IP carries its own CDC constraints) - tidy up.

---

### Step 12 (Stretch Goal): PL Digital Down-Conversion (DDC) & Multi-Rate Decimation
* **Goal**: Implement digital down-conversion and decimation filters directly in the Zynq PL to downsample the 80 MSPS wideband stream into narrowband channels (e.g. 10 MSPS, 5 MSPS, 2.5 MSPS, 1 MSPS, 250 ksps) with high SNR and reduced network throughput.
* **Key Tasks**:
  - Programmable NCO (Direct Digital Synthesizer) & complex multiplier in PL for fine frequency shifting within the 80 MHz capture window.
  - Cascaded Integrator-Comb (CIC) decimation filter core.
  - FIR compensation and channel shaping filter for sharp cutoff and flat passband.
  - Dynamic decimation bypass/select multiplexer controlled via AXI-Lite register bank.
* **Artifacts**:
  - `fpga/hdl/ddc/nco_mixer.v`
  - `fpga/hdl/ddc/cic_decimator.v`
  - `fpga/hdl/ddc/fir_halfband.v`
  - `fpga/hdl/ddc/ddc_top.v`
  - `fpga/tb/tb_ddc.v`
* **Verification**:
  - Simulation confirms stopband attenuation > 60 dB and accurate decimation.
  - SDR++ selects lower sample rates (e.g. 2.5 MSPS) with reduced network bandwidth and pristine narrowband reception.

---

## Risk & Mitigation Matrix

| Risk / Challenge | Impact | Mitigation Strategy |
|---|---|---|
| **ESP32-S3 Internal SRAM Contention** | Jitter & corrupted samples | Strict linker script memory banking (`memory.ld`); Core 0 and Core 1 operate in independent L1 SRAM banks during the timed transmit kernel. |
| **I/O Voltage Mismatch (3.3V vs 1.8V)** | Hardware damage or non-functional I/O | MBCC-BK0 VCCO jumper explicitly verified and set to 3.3V (`LVCMOS33`) before connecting ESP32. |
| **High-Speed Clock Skew on GPIO** | Sampling errors / bit corruption | Forward continuous 20 MHz I2S clock from ESP GPIO 41 to an FPGA **MRCC** pin; derive 240 MHz sampling clock in PL MMCM; calibrate phase alignment. |
| **Gigabit Ethernet Bandwidth Ceiling** | Cannot stream raw 80 MSPS (160-200 MB/s) continuously over 1 GbE | 80 MSPS is stored in 256–512 MiB DRAM buffer for snapshot bursts; PL DDC decimation (Step 9) enables continuous real-time streaming at <= 20 MSPS. |
| **Vivado Reproducibility** | GUI-dependent state loss | All block designs, IP configurations, and builds are 100% defined in version-controlled TCL scripts (`fpga/tcl/`). |
