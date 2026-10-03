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
  - Minimal Linux OS with custom device tree, DMA driver (CMA/UIO), and `rtl_tcp` server daemon.

---

## Project Structure

```
wifisdr/
├── .gitignore               # Excludes all build outputs and temporary artifacts
├── Readme.md                # Project overview, architecture, and hardware guide
├── PLAN.md                  # Comprehensive step-by-step master development plan
├── esp32/                   # ESP32-S3 bare-metal / ESP-IDF firmware source
├── fpga/                    # Vivado gateware project, RTL, constraints, and TCL scripts
│   ├── hdl/                 # Verilog / SystemVerilog RTL modules
│   ├── constraints/         # Xilinx Design Constraints (.xdc)
│   └── tcl/                 # Non-project / batch automation scripts
├── host/                    # Host software: rtl_tcp server daemon & tools
└── scripts/                 # Utility and build automation scripts
```

---

## Development Strategy & Git Protocol

Following the project governance rules:
1. Each step in `PLAN.md` is developed independently and committed with a clean git commit.
2. Only necessary source code, configuration scripts, RTL, and documentation are tracked in git; generated files (bitstreams, logs, object files) are excluded.
3. Steps proceed nominally one at a time to allow thorough verification before advancing.
