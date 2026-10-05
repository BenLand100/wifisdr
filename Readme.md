# WiFiSDR: 80 MSPS ESP32-S3 SDR with Zynq-7000 MicroZed

## Overview

WiFiSDR transforms an **ESP32-S3** microcontroller into a high-performance 80 MSPS Software-Defined Radio (SDR) front-end interfaced with a **Xilinx Zynq-7000 MicroZed** (mounted on an **MBCC-BK0** Breakout Carrier Card). 

By leveraging undocumented hardware diagnostic capabilities in the ESP32-S3's internal Wi-Fi/Bluetooth radio, raw baseband 10-bit In-phase (I) and Quadrature (Q) samples are captured directly from the radio ADC at 80 MSPS. Both Xtensa LX7 CPU cores run bare-metal assembly loops using single-cycle dedicated GPIO instructions (`wur.gpio_out`) to clock 16 bits of packed data in parallel into the Zynq Programmable Logic (PL). The FPGA deserializes the stream, writes it directly into DDR3 DRAM via AXI HP DMA, and a lightweight Linux system on the Zynq Processing System (PS) serves the IQ stream over Ethernet using the standard `rtl_tcp` protocol.

```
+------------------------------------+          +--------------------------------------------+
|         ESP32-S3 (SDR Front-End)   |          |      Zynq-7000 MicroZed + MBCC-BK0         |
|                                    |          |                                            |
|  2.4 GHz RF / Baseband ADC         |          |  [PL - Programmable Logic]                 |
|  (80 MSPS 10-bit I/Q Pairs)        |          |                                            |
|         │                          |          |  20 MHz CLK (MRCC) ──► MMCM (240/120 MHz)  |
|         ▼                          |          |                               │            |
|  4x 64 KiB Rotating SRAM Buffers   |          |  16-bit Parallel Data ──► Deserializer     |
|         │                          |          |  (Lane 0 & Lane 1)        & Depacker       |
|         ▼                          | 16 GPIO  |                               │            |
|  Dual Xtensa Cores (240 MHz)       |─────────►|  AXI-Stream Packets ──────────┘            |
|  - Core 0: Lane 0 (8 bits GPIO)    |          |       │                                    |
|  - Core 1: Lane 1 (8 bits GPIO)    |          |       ▼                                    |
|  - Instructions: `wur.gpio_out`    |          |  AXI DMA (Scatter-Gather / Circular Ring)  |
|                                    |          |       │ (AXI HP0 Port)                     |
|  Forwarded Reference Clock         | 20 MHz   |       ▼                                    |
|  - I2S Peripheral on GPIO 41       |─────────►|  512 MiB DDR3 Shared DRAM                  |
+------------------------------------+          |       │                                    |
                                                |  [PS - Processing System (Dual Cortex-A9)] |
                                                |       ▼                                    |
                                                |  Lightweight Linux + Kernel DMA Ring Buffer|
                                                |       │                                    |
                                                |       ▼                                    |
                                                |  rtl_tcp Server Daemon (Gigabit Ethernet)  |
                                                +--------------------------------------------+
```

---

## Hardware Connection & Interfacing Advice

### 1. Board & Carrier Overview
* **MicroZed SOM**: Xilinx Zynq-7000 (XC7Z010 or XC7Z020) with 1 GB DDR3, Gigabit Ethernet, and MicroHeaders `JX1` and `JX2` exposing PL Bank 34 and Bank 35 I/O.
* **MBCC-BK0 Breakout Carrier Card (AES-MBCC-BRK-G)**: Mates with MicroZed `JX1` and `JX2` and breaks out 100 PL user I/Os onto two 2x30 0.1" (2.54 mm pitch) pin headers (`J4` and `J5`), alongside prototyping pads and voltage selection jumpers.
* **ESP32-S3**: Soldered to the bottom/carrier card breakout area.

### 2. Voltage Level Matching (VCCO) — Critical
* **ESP32-S3 I/O Voltage**: Fixed at **3.3V LVCMOS**.
* **MicroZed PL Banks**: Bank 34 and Bank 35 voltages (`VCCO_34`, `VCCO_35`) are **not** powered by the MicroZed module; they are supplied by the carrier board.
* **Carrier Jumper Configuration**: On the MBCC-BK0 carrier card, locate the VCCO voltage selector jumpers for the target bank and set them to **3.3V** (`LVCMOS33`).
  > [!IMPORTANT]
  > Never connect the ESP32-S3 to an FPGA bank configured for 1.8V or 2.5V without level shifters. Setting the MBCC-BK0 bank jumper to **3.3V** provides direct, seamless electrical compatibility without requiring any external level translation ICs.

### 3. Bank Selection & Routing Guidance
We recommend routing all 17 signal lines (16 data + 1 clock) to a **single PL Bank** (either **Bank 34 via JX2/J5** or **Bank 35 via JX1/J4**):
* **Matching delays & skew**: Keeping all bus signals within the same FPGA I/O bank minimizes intra-bus delay variation.
* **Single VCCO Rail**: Requires configuring only one bank jumper to 3.3V.
* **Short, direct wiring**: Keep wire lengths below 5–7 cm and matched to within ~1 cm. Use solid core wire or a ribbon cable with interleaved ground wires.
* **Grounding**: Connect at least 3–4 ground lines evenly distributed across the bus between the ESP32-S3 and MBCC-BK0 ground pins to minimize ground bounce when 16 outputs switch simultaneously at high speed.

### 4. Clock-Capable Pin Allocation (MRCC) — Critical
* The ESP32-S3 generates a continuous **20 MHz reference clock** from its internal hardware I2S master clock output on **GPIO 41**.
* This clock line **MUST** be routed to a **Multi-Region Clock Capable (MRCC)** pin on the Zynq FPGA (preferably the `_P` half of the differential clock pair, e.g., `IO_LxxP_T..._MRCC_34/35`).
* An MRCC pin allows direct access to the Zynq PL Global Clock Buffers (`BUFG`) and Clock Management Tiles (`MMCME2_ADV` / `PLLE2_ADV`) without inducing excessive jitter or triggering Vivado place-and-route DRC errors.

### 5. Recommended Pin Mapping Table

| Signal | ESP32-S3 Pin | Function | Zynq PL Bank / Pin Type | Notes |
|---|---|---|---|---|
| **CLK_20M** | **GPIO 41** | Forwarded I2S 20 MHz Clock | **MRCC_P Pin** in Bank 34 or 35 | Dedicated Clock Capable Pin |
| **DATA[0]** | GPIO 4 | Lane 0 Bit 0 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[1]** | GPIO 5 | Lane 0 Bit 1 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[2]** | GPIO 6 | Lane 0 Bit 2 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[3]** | GPIO 7 | Lane 0 Bit 3 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[4]** | GPIO 15 | Lane 0 Bit 4 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[5]** | GPIO 16 | Lane 0 Bit 5 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[6]** | GPIO 17 | Lane 0 Bit 6 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[7]** | GPIO 18 | Lane 0 Bit 7 (Core 0) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[8]** | GPIO 3 | Lane 1 Bit 0 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[9]** | GPIO 46 | Lane 1 Bit 1 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[10]** | GPIO 9 | Lane 1 Bit 2 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[11]** | GPIO 10 | Lane 1 Bit 3 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[12]** | GPIO 11 | Lane 1 Bit 4 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[13]** | GPIO 12 | Lane 1 Bit 5 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[14]** | GPIO 13 | Lane 1 Bit 6 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **DATA[15]** | GPIO 14 | Lane 1 Bit 7 (Core 1) | PL I/O (Bank 34 or 35) | Fast dedicated GPIO |
| **GND** | GND | Common Return Path | Header GND (Multiple Pins) | Connect at least 3-4 ground returns |
| **VCC** | 5V / 3.3V | Power Supply | Carrier 5V or regulated 3.3V | Clean decoupling recommended |

---

## Toolchain & Build Environment

* **FPGA / Vivado**:
  - Tool: AMD/Xilinx Vivado Design Suite (`/opt/vivado/2026.1/Vivado/bin/vivado`).
  - Strategy: Fully scriptable, non-project/project TCL workflows (`tcl/`). Bitstreams and intermediate runs are **not** committed to git; everything is generated deterministically from source RTL, constraints (`.xdc`), and TCL scripts.
* **ESP32-S3 Firmware**:
  - Tool: Espressif ESP-IDF (v5.x) / `xtensa-esp32s3-elf-gcc` bare-metal toolchain with custom linker script (`memory.ld`) to prevent SRAM bank stall contention.
* **Zynq PS Linux**:
  - Minimal Linux OS with custom device tree (`system-user.dtsi`), 256 MiB uncached DMA memory carveout, UIO drivers, Dropbear SSH server, and `rtl_tcp` server daemon.

---

## Technical Documentation (`docs/`)

Comprehensive technical specifications, pin tables, timing closure details, and driver manuals are maintained under [`docs/`](docs/):

* [`docs/README.md`](docs/README.md): Documentation index and architecture summary.
* [`docs/ESP32S3_RADIO_SDR.md`](docs/ESP32S3_RADIO_SDR.md): Baseband radio registers, 80 MSPS ADC capture, and SIMD packing.
* [`docs/ESP32S3_FIRMWARE_AND_BUILD.md`](docs/ESP32S3_FIRMWARE_AND_BUILD.md): Bare-metal dual-core firmware, SRAM bank isolation, and assembly kernel.
* [`docs/HARDWARE_MICROZED_MBCC.md`](docs/HARDWARE_MICROZED_MBCC.md): MicroZed SOM, MBCC-BK0 carrier headers, and 3.3V `VCCO` jumper setup.
* [`docs/HARDWARE_WIRING.md`](docs/HARDWARE_WIRING.md): Master pinout, MRCC dedicated clock routing, and grounding guidance.
* [`docs/FPGA_AND_STREAMING_ARCHITECTURE.md`](docs/FPGA_AND_STREAMING_ARCHITECTURE.md): Gateware block design, CDC Gray FIFO, AXI DMA HP0, timing closure (+0.265 ns WNS), and build quirks.
* [`docs/LINUX_HOST_AND_STREAMING.md`](docs/LINUX_HOST_AND_STREAMING.md): Linux device tree, 256 MiB DMA ring buffer driver, CLI tools, and `rtl_tcp` network streaming protocol.
* [`docs/MICROZED_BOOT_AND_ROOTFS_GUIDE.md`](docs/MICROZED_BOOT_AND_ROOTFS_GUIDE.md): MicroZed OS & RootFS deployment guide (Pre-built BSPs, Buildroot, PetaLinux, BootGen `BOOT.BIN`, and SD boot jumpers).

---

## Host Software & CLI Verification Suite

The host software is located in [`host/`](host/) and compiles with `make -C host`:

### 1. `wifisdr-ctl` (PL Register Control)
```bash
# Display hardware diagnostics (MMCM lock, CRC errors, frame counter, active mode)
wifisdr-ctl --status

# Select synthetic test patterns
wifisdr-ctl --ramp --div 2     # Monotonic counter ramp
wifisdr-ctl --tone             # Complex CW sinusoid
wifisdr-ctl --prbs             # PRBS noise generator

# Switch to live ESP32-S3 radio reception
wifisdr-ctl --live

# Soft reset PL depacker and FIFOs
wifisdr-ctl --reset
```

### 2. `wifisdr-capture` (High-Speed DMA Capture & Packet Validator)
```bash
# Capture 200 frames and perform deep packet integrity verification
wifisdr-capture --count 200 --verify

# Stream raw 80 MSPS IQ samples to a file
wifisdr-capture --count 0 --out /tmp/stream.raw

# Pipe raw samples to stdout for external processing
wifisdr-capture --count 100 --out - | csdr ...
```

### 3. `wifisdr-diag` (Hardware Self-Test)
Automated end-to-end diagnostic verifying register mapping, counter monotonicity, and carrier RMS power:
```bash
wifisdr-diag
```

### 4. `rtl_tcp_server` (Network SDR Server)
Serves raw IQ samples over TCP port 1234 to remote client software (**SDR++, GQRX, SDR#, WebSDR, GNU Radio**):
```bash
# Start server listening on port 1234 (standard 8-bit unsigned RTL-SDR mode)
rtl_tcp_server --port 1234

# Start server in high-dynamic-range 16-bit signed mode
rtl_tcp_server --port 1234 --raw16
```

---

## Remote Access & Networking

The system startup script ([`os/scripts/init_wifisdr.sh`](os/scripts/init_wifisdr.sh)) runs automatically at boot:
* **Networking**: Requests an IP address via DHCP on `eth0`; automatically falls back to static IP `192.168.1.100` (`255.255.255.0`). (Configurable via `WIFISDR_IP`, current target `192.168.1.217`).
* **SSH Access**: Dropbear SSH server runs on port 22 with root access enabled.
* **Performance**: Forces both Cortex-A9 CPU cores into `performance` frequency governor mode to prevent streaming underruns.

---

## Device Interaction & Management Scripts

All interaction, file transfer, and firmware/gateware flashing are handled through standardized, executable scripts.

> [!IMPORTANT]
> **Invoke As Scripts**:
> Always execute scripts directly (e.g., `./scripts/esp_ctl.py ping`, `./scripts/zed_run.py wifisdr-ctl --status`, `./esp32/flash.sh`).
> **Do not prefix them with their interpreter commands** (avoid `python3 ./scripts/...` or `bash ./scripts/...`).
> All scripts have executable permissions and standard shebang lines.

### Summary Table

| Device | Action | Script | Example Usage |
|---|---|---|---|
| **ESP32-S3** | Send Commands | [`scripts/esp_ctl.py`](scripts/esp_ctl.py) | `./scripts/esp_ctl.py ping`<br>`./scripts/esp_ctl.py start`<br>`./scripts/esp_ctl.py freq 2412000000` |
| **ESP32-S3** | Flash Firmware | [`esp32/flash.sh`](esp32/flash.sh)<br>*(symlink: [`scripts/esp_flash.sh`](scripts/esp_flash.sh))* | `./esp32/flash.sh`<br>`./esp32/flash.sh /dev/ttyACM0 921600` |
| **MicroZed** | Send Commands | [`scripts/zed_run.py`](scripts/zed_run.py) | `./scripts/zed_run.py wifisdr-ctl --status`<br>`./scripts/zed_run.py uname -a` |
| **MicroZed** | Interactive SSH | [`scripts/zed_ssh.sh`](scripts/zed_ssh.sh) | `./scripts/zed_ssh.sh` |
| **MicroZed** | Copy Files | [`scripts/zed_cp.py`](scripts/zed_cp.py) | `./scripts/zed_cp.py host/bin/wifisdr-ctl :/usr/bin/wifisdr-ctl`<br>`./scripts/zed_cp.py :/tmp/stream.raw ./scratch/stream.raw` |
| **MicroZed** | Fast Network SCP | [`scripts/zed_scp.sh`](scripts/zed_scp.sh) | `./scripts/zed_scp.sh outputs/wifisdr.bit :/mnt/boot/wifisdr.bit` |
| **MicroZed** | Flash Bitstream (PL) | [`scripts/zed_flash_bitstream.sh`](scripts/zed_flash_bitstream.sh) | `./scripts/zed_flash_bitstream.sh`<br>`./scripts/zed_flash_bitstream.sh --reboot` |
| **MicroZed** | Flash SD Card | [`os/scripts/populate_sdcard.sh`](os/scripts/populate_sdcard.sh) | `./os/scripts/populate_sdcard.sh /media/$USER/BOOT /media/$USER/rootfs` |

### Key Details & Fallbacks
* **ESP32 Control (`scripts/esp_ctl.py`)**: Communicates with ESP32-S3 over USB CDC (`/dev/ttyACM0`). Commands: `ping`, `status`, `start`, `stop`, `freq <hz>`, `gain <val>`, `raw "<cmd>"`.
* **MicroZed Remote Execution (`scripts/zed_run.py`)**: Tries SSH first (`root@192.168.1.217`); if SSH is unreachable (e.g. offline network or isolated sandbox), it automatically falls back to serial console (`/dev/ttyUSB0`) with automated login and exit status tracking.
* **MicroZed File Transfer (`scripts/zed_cp.py`)**: Uses SCP when the network is online, and seamlessly falls back to chunked base64 transfer with MD5 verification over `/dev/ttyUSB0` serial if network is down.
* **Bitstream Flashing (`scripts/zed_flash_bitstream.sh`)**: Stages the gateware bitstream to `/mnt/boot/wifisdr.bit` (loaded by U-Boot on boot) and `/lib/firmware/wifisdr.bit`, and live-reloads the PL via `/sys/class/fpga_manager/fpga0/firmware`.

---

## Project Structure

```
wifisdr/
├── .gitignore               # Excludes all build outputs and temporary artifacts
├── Readme.md                # Project overview, architecture, and hardware guide
├── PLAN.md                  # Comprehensive step-by-step master development plan
├── docs/                    # Technical documentation & hardware specifications
├── esp32/                   # ESP32-S3 bare-metal / ESP-IDF firmware source
├── fpga/                    # Vivado gateware project, RTL, constraints, and TCL scripts
│   ├── hdl/                 # Verilog RTL modules (MMCM, depacker, CDC FIFO, AXI-Lite)
│   ├── constraints/         # Xilinx Design Constraints (microzed_wifisdr.xdc)
│   ├── tb/                  # Simulation testbenches
│   └── tcl/                 # Headless batch build and block design scripts
├── host/                    # Host software: drivers, CLI tools & rtl_tcp daemon
│   ├── lib/                 # Hardware memory map, UIO, and DMA ring buffer libraries
│   ├── cli/                 # wifisdr-ctl, wifisdr-capture, wifisdr-diag
│   └── server/              # rtl_tcp_server daemon
├── os/                      # Linux OS configuration for MicroZed PS
│   ├── devicetree/          # Device tree overlay reserving 256MB DMA memory
│   └── scripts/             # Startup scripts (init_wifisdr.sh) and SD staging
└── scripts/                 # Simulation and verification scripts
```

---

## Development Strategy & Git Protocol

Following the project governance rules:
1. Each step in `PLAN.md` is developed independently and committed with a clean git commit.
2. Only necessary source code, configuration scripts, RTL, and documentation are tracked in git; generated files (bitstreams, logs, object files) are excluded.
3. Steps proceed nominally one at a time to allow thorough verification before advancing.

