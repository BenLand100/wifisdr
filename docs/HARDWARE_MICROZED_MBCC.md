# MicroZed & MBCC-BK0 Carrier Board Hardware Guide

This document records the hardware specifications, electrical considerations, and wiring instructions for interfacing the ESP32-S3 SDR front-end with the **Xilinx Zynq-7000 MicroZed** mounted on an **MBCC-BK0 Breakout Carrier Card (AES-MBCC-BRK-G)**.

---

## 1. Hardware Architecture

* **MicroZed SOM**:
  * Zynq-7000 All Programmable SoC (XC7Z010-1CLG400C or XC7Z020-1CLG400C)
  * Dual ARM Cortex-A9 MPCore up to 667 MHz
  * 1 GB DDR3 SDRAM (32-bit bus connected directly to Processing System)
  * 10/100/1000 Gigabit Ethernet PHY (PS Gigabit Ethernet Controller)
  * MicroHeaders `JX1` and `JX2` (100-pin high-density connectors) routing 100 PL user I/Os:
    * `JX1`: Primarily connects to **Bank 35** and part of Bank 13
    * `JX2`: Primarily connects to **Bank 34** and part of Bank 13
* **MBCC-BK0 (AES-MBCC-BRK-G) Carrier Card**:
  * Breakout board providing simple 0.1" (2.54 mm pitch) access to all 100 PL I/O lines
  * Header `J4`: Breaks out `JX1` (Bank 35 PL I/O)
  * Header `J5`: Breaks out `JX2` (Bank 34 PL I/O)
  * On-board voltage regulator providing 5V input power to the MicroZed SOM and user-selectable PL bank voltages (`VCCO_34` and `VCCO_35`).

---

## 2. Voltage Level Matching (`VCCO`)

> [!CAUTION]
> MicroZed PL I/O banks are **not powered** by the MicroZed module itself. The carrier board must supply `VCCO` to Banks 34 and 35.

* **ESP32-S3 Signaling**: 3.3V LVCMOS (`LVCMOS33`).
* **Carrier Card Voltage Jumpers**:
  * The MBCC-BK0 features jumper headers to select the PL bank voltage: 1.8V, 2.5V, or 3.3V.
  * **Configuration**: Set the jumper for the target bank (Bank 34 via `J5` recommended) to **3.3V**.
  * **Result**: The Zynq-7000 PL I/O buffers for that bank will operate at 3.3V LVCMOS, allowing direct connection to the ESP32-S3 without level-shifting ICs or resistor dividers.

---

## 3. Clock-Capable Pin Allocation (MRCC vs. SRCC)

In Xilinx 7-Series / Zynq-7000 FPGAs:
* **MRCC (Multi-Region Clock Capable)** pins can drive global clock buffers (`BUFG`), clock management tiles (`MMCME2_ADV`, `PLLE2_ADV`) in their own clock region and adjacent clock regions.
* **SRCC (Single-Region Clock Capable)** pins can only drive resources in their local clock region.
* **Rule**: ESP32-S3 **GPIO 41** (carrying the 20 MHz forwarded clock) **must** connect to an **MRCC P-side pin** (`IO_LxxP_T..._MRCC_xx`).
* Connecting to an ordinary I/O pin or an N-side pin would require routing clock signals through general fabric interconnects, resulting in excessive phase jitter and Vivado implementation routing errors (`[Place 30-574]`).

---

## 4. Signal Wiring Table (Bank 34 Recommendation)

Connecting all signals to **Bank 34** (Header `J5` on MBCC-BK0) is recommended for delay consistency and single-bank supply management:

| Signal | ESP32-S3 Pin | Function | Bank 34 Pin Type | Target Header |
|---|---|---|---|---|
| **CLK_20M** | **GPIO 41** | 20 MHz Forwarded I2S Clock | **IO_LxxP_T..._MRCC_34** | J5 (Bank 34) |
| **DATA[0]** | GPIO 4 | Core 0 Lane 0 Bit 0 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[1]** | GPIO 5 | Core 0 Lane 0 Bit 1 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[2]** | GPIO 6 | Core 0 Lane 0 Bit 2 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[3]** | GPIO 7 | Core 0 Lane 0 Bit 3 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[4]** | GPIO 15 | Core 0 Lane 0 Bit 4 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[5]** | GPIO 16 | Core 0 Lane 0 Bit 5 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[6]** | GPIO 17 | Core 0 Lane 0 Bit 6 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[7]** | GPIO 18 | Core 0 Lane 0 Bit 7 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[8]** | GPIO 3 | Core 1 Lane 1 Bit 0 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[9]** | GPIO 46 | Core 1 Lane 1 Bit 1 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[10]** | GPIO 9 | Core 1 Lane 1 Bit 2 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[11]** | GPIO 10 | Core 1 Lane 1 Bit 3 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[12]** | GPIO 11 | Core 1 Lane 1 Bit 4 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[13]** | GPIO 12 | Core 1 Lane 1 Bit 5 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[14]** | GPIO 13 | Core 1 Lane 1 Bit 6 | Single-Ended PL I/O | J5 (Bank 34) |
| **DATA[15]** | GPIO 14 | Core 1 Lane 1 Bit 7 | Single-Ended PL I/O | J5 (Bank 34) |
| **GND** | GND | Signal Ground Return | Header GND | J5 GND (x3-4 pins) |
| **VCC** | 3.3V / 5V | Power Input | Regulated 3.3V / 5V | MBCC Power Header |

---

## 5. Physical Soldering & Signal Integrity Advice

1. **Wire Lengths**: Keep all 16 data wires and the clock wire as short as possible (ideally **< 50 mm**, maximum 70 mm).
2. **Length Matching**: Match the lengths of all data lines to within **±5 mm** of each other to minimize skew at the 240 MHz sampling point.
3. **Ground Returns**: Ground return paths must be adjacent to high-speed signal wires. Solder at least **3 to 4 ground wires** distributed evenly across the data bus connector to prevent ground bounce and crosstalk.
4. **Power Decoupling**: Place a 10 µF tantalum or ceramic capacitor and a 0.1 µF ceramic capacitor directly across the ESP32-S3 3.3V and GND power pins to suppress transient supply dips during RF PLL locking and core bursts.
