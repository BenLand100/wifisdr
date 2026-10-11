# Hardware Wiring & Physical Pinout Specification

This document details the exact physical wiring, package pin mappings, jumper settings, and soldering instructions for connecting the **ESP32-S3** to the **MBCC-BK0 (AES-MBCC-BRK-G)** Breakout Carrier Card supporting the **Zynq-7000 MicroZed** (XC7Z010 / XC7Z020 in CLG400 package).

---

## 1. Carrier Card Voltage Configuration (MANDATORY)

Before connecting any wires:
1. Locate the **VCCO Jumper** for **Bank 34** on the MBCC-BK0 carrier board.
2. Ensure the jumper is placed in the **3.3V position** (NOT 1.8V or 2.5V).
3. Verify with a digital multimeter that the VCCO test point / power rail for Bank 34 reads **+3.3V DC** relative to ground when the board is powered.

> [!CAUTION]
> The ESP32-S3 outputs 3.3V LVCMOS signals. Applying 3.3V to a Zynq bank powered at 1.8V or 2.5V will forward-bias the internal ESD protection diodes and damage the FPGA.

---

## 2. Primary Pinout: Bank 34 (Header `J5`)

Header **`J5`** on the MBCC-BK0 carries signals from **Bank 34** (mezzanine connector `JX2`). All signals are kept within Bank 34 byte groups `T0` and `T1`, ensuring uniform trace length, matched delay characteristics, and zero inter-bank skew.

### Pin Interconnect Table

| Signal Name | ESP32-S3 Source Pin | Zynq Package Pin (Bank 34) | Zynq Pin Function | MBCC-BK0 Header J5 Pin | Function / Direction |
|---|---|---|---|---|---|
| **CLK_20M** | **GPIO 41** | **U18** | **IO_L12P_T1_MRCC_34** | *Designated J5 Pin* | **Forwarded 20 MHz Clock** (ESP32 -> Zynq PL) |
| **LANE0[0]** | GPIO 4 | **T11** | IO_L1P_T0_34 | J5 | Core 0 Data Bit 0 |
| **LANE0[1]** | GPIO 5 | **T10** | IO_L1N_T0_34 | J5 | Core 0 Data Bit 1 |
| **LANE0[2]** | GPIO 6 | **T12** | IO_L2P_T0_34 | J5 | Core 0 Data Bit 2 |
| **LANE0[3]** | GPIO 7 | **U12** | IO_L2N_T0_34 | J5 | Core 0 Data Bit 3 |
| **LANE0[4]** | GPIO 15 | **V12** | IO_L4P_T0_34 | J5 | Core 0 Data Bit 4 |
| **LANE0[5]** | GPIO 16 | **W13** | IO_L4N_T0_34 | J5 | Core 0 Data Bit 5 |
| **LANE0[6]** | GPIO 17 | **T14** | IO_L5P_T0_34 | J5 | Core 0 Data Bit 6 |
| **LANE0[7]** | GPIO 18 | **T15** | IO_L5N_T0_34 | J5 | Core 0 Data Bit 7 |
| **LANE1[0]** | GPIO 3 | **P14** | IO_L6P_T0_34 | J5 | Core 1 Data Bit 0 |
| **LANE1[1]** | GPIO 46 | **R14** | IO_L6N_T0_VREF_34 | J5 | Core 1 Data Bit 1 |
| **LANE1[2]** | GPIO 9 | **Y16** | IO_L7P_T1_34 | J5 | Core 1 Data Bit 2 |
| **LANE1[3]** | GPIO 10 | **Y17** | IO_L7N_T1_34 | J5 | Core 1 Data Bit 3 |
| **LANE1[4]** | GPIO 11 | **W14** | IO_L8P_T1_34 | J5 | Core 1 Data Bit 4 |
| **LANE1[5]** | GPIO 12 | **Y14** | IO_L8N_T1_34 | J5 | Core 1 Data Bit 5 |
| **LANE1[6]** | GPIO 13 | **V15** | IO_L10P_T1_34 | J5 | Core 1 Data Bit 6 |
| **LANE1[7]** | GPIO 14 | **W15** | IO_L10N_T1_34 | J5 | Core 1 Data Bit 7 |
| **UART_TX**  | GPIO 44 (RX) | **U14** | IO_L11P_T1_34 | J5 | Control Serial Out (MicroZed -> ESP32) |
| **UART_RX**  | GPIO 43 (TX) | **U15** | IO_L11N_T1_SRCC_34 | J5 | Control Serial In (ESP32 -> MicroZed) |
| **ESP_RST_N**| EN / CHIP_PU | **U13** | IO_L3P_T0_DQS_34 (`L3P_T0_34`) | J5 | Active-Low Hardware Reset Out (Zynq PL -> ESP32) |
| **ESP_BOOT_N**| GPIO 0 (BOOT)| **V13** | IO_L3N_T0_DQS_34 (`L3N_T0_34`) | J5 | Active-Low Bootloader Strapping (Zynq PL -> ESP32) |
| **GND** | GND (Thermal / Pins) | GND | Ground Return | J5 Ground Pins | Ground Return (x4 wires) |
| **3V3 / 5V** | 3V3 / 5V In | 3V3 / 5V Rail | Power Supply | Carrier Power | Clean decoupled rail |

---

## 3. Why Pin U18 for Clock Input?

In Xilinx 7-Series / Zynq-7000 FPGAs:
* **`U18`** is the `_P` (positive) pin of differential pair `IO_L12_T1_MRCC_34`.
* It is a **Multi-Region Clock Capable (MRCC)** pin directly connected to the dedicated clock routing backbone and the `MMCME2_ADV` clock management tile in Clock Region `X0Y1` (Bank 34).
* The alternative MRCC pin `N18` is occupied on some MicroZed revisions by the on-board 50 MHz PL oscillator, making **`U18`** the optimal and uncontested choice for the external 20 MHz forwarded clock.

---

## 4. Alternate Pinout: Bank 35 (Header `J4`)

If Bank 34 is needed for other peripherals, **Bank 35** via Header **`J4`** can be used by updating `fpga/constraints/microzed_wifisdr.xdc`:

* **Clock (GPIO 41)**: Package Pin **`K17`** (`IO_L12P_T1_MRCC_35`)
* **Lane 0 (GPIO 4, 5, 6, 7, 15, 16, 17, 18)**: Pins `D19, D20, E17, D18, E18, E19, F16, F17`
* **Lane 1 (GPIO 3, 46, 9, 10, 11, 12, 13, 14)**: Pins `M19, M20, M17, M18, L19, L20, K19, J19`
* Set Bank 35 VCCO jumper to **3.3V**.

---

## 5. Physical Soldering Instructions

1. **Wire Gauge & Type**:
   * Use 28 AWG to 30 AWG stranded or solid core Kynar/wire-wrap wire.
   * Ribbon cable (e.g. 20-conductor flat cable) with alternating signal and ground wires is ideal.
2. **Length Budget**:
   * Total wire length between ESP32-S3 and MBCC-BK0 pins must not exceed **50 mm (2 inches)**.
   * Match the lengths of all 16 data wires and the clock wire to within **±5 mm** (~30 ps propagation skew).
3. **Grounding & Noise Control**:
   * Connect **at least 3 to 4 ground wires** between the ESP32 ground pads and the MBCC-BK0 ground pins, distributed across the header.
   * Solder a **10 µF tantalum or X7R ceramic capacitor** and a **0.1 µF 0603/0805 capacitor** directly across the 3.3V and GND pins of the ESP32-S3 module.
