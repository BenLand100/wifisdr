# ESP32-S3 Undocumented Radio & SDR Architecture Reference

This document serves as the comprehensive, authoritative technical reference for the **undocumented radio capabilities, internal hardware registers, receive (RX) and transmit (TX) mechanisms, diagnostic test modes, and silicon quirks** of the Espressif **ESP32-S3** microcontroller as utilized in the WiFiSDR platform and broader SDR reverse-engineering community.

---

## 1. Executive Architectural Summary

Standard Espressif documentation presents the ESP32-S3 as a dual-core Xtensa LX7 microcontroller with fixed-function IEEE 802.11b/g/n Wi-Fi and Bluetooth 5 (LE) baseband modems. In this standard mode, application software only accesses high-level MAC-layer frames or 802.11 Channel State Information (CSI).

However, built into the silicon is an extensive **undocumented hardware test, calibration, and diagnostic subsystem** (historically utilized by factory test routines in `librftest.a` and uncovered by the SDR community in projects like `eSpDR`, `ESP-SDR` / `ESPARGOS`, and `esp32-sdr-trx`). This subsystem permits:
1. **Raw Baseband ADC Dumping (RX)**: Direct memory-mapped access to digitize raw 10-bit signed complex In-phase (I) and Quadrature (Q) samples straight from the RF front-end into internal SRAM at up to **80 MSPS** (320 MB/s), completely bypassing the Wi-Fi/BT demodulator.
2. **Wideband RF Synthesizer Tuning**: Continuous Local Oscillator (LO) tuning across **1.84 GHz to 2.79 GHz** (far exceeding standard 2.412–2.484 GHz channels 1–14) utilizing a 24-bit Fractional-N Sigma-Delta Modulator (SDM) and an undocumented 5/6 LO conversion divider.
3. **Direct Hardware Gain Staging**: Direct register control over RF Low-Noise Amplifiers (LNA), Baseband Programmable Gain Amplifiers (PGA/VGA), and analog RC channel-select filters via the internal Packet/Peripheral Bus (`PBUS`).
4. **Transmit (TX) & Test Signal Capabilities**: Silicon capabilities for generating unmodulated continuous-wave (CW) test carriers, high-speed polar modulation (NFM, USB/LSB, digital modes), and cycle-accurate SIMD parallel streaming over dedicated GPIO lines (`wur.gpio_out`).
5. **Integrated Diagnostic Modes**: Built-in firmware and gateware pattern generators (monotonic counters, quadrature DDS tones, Galois LFSR PRBS noise, and walking-one pin continuity).

---

## 2. Undocumented Baseband I/Q Dump Engine (RX)

### 2.1 Hardware Architecture & Data Flow
The ESP32-S3 Wi-Fi receiver contains two high-speed flash ADCs digitizing the analog I and Q baseband signals. In normal operation, these ADCs feed the OFDM/DSSS demodulator pipeline. In diagnostic dump mode, the demodulator is bypassed and a dedicated hardware DMA-like ring writer writes raw samples directly into designated physical SRAM banks.

```
       +─────────────────────────────────────────────────────────────+
       |                  ESP32-S3 Direct-Conversion RF              |
       |                                                             |
Ant ──►│ LNA ──► Mixer ──► 40MHz RC LPF ──► 10-bit Flash ADC (I) ───┐│
       │           ▲                                                ││
       │      RFPLL LO                                              ▼▼
       │           ▼                                        [Hardware Dump Engine]
       │ LNA ──► Mixer ──► 40MHz RC LPF ──► 10-bit Flash ADC (Q) ───┘│
       +─────────────────────────────────────────────────────────────+
                                       │ (Writes 32-bit words @ 80 MSPS = 320 MB/s)
                                       ▼
                       +───────────────────────────────+
                       | Internal SRAM Capture Buffers |
                       | Bank 0: 0x3FCB0000 (Core 0)   |
                       | Bank 1: 0x3FCC0000 (Core 1)   |
                       +───────────────────────────────+
```

### 2.2 Native Word Layout
The dump engine writes each sample pair as a 32-bit little-endian word into SRAM:
* **Bits `[9:0]`**: 10-bit signed In-Phase sample ($I$), two's complement ($\text{Range: } -512 \dots +511$).
* **Bits `[19:10]`**: 10-bit signed Quadrature sample ($Q$), two's complement ($\text{Range: } -512 \dots +511$).
* **Bits `[31:20]`**: Unused / padding (reads as `0x000` or AGC state metadata depending on `DUMP_CONFIG_REG`).

### 2.3 Sampling Rates
* **80 MSPS (Full Rate)**: Default baseband sampling rate (80,000,000 complex pairs/sec), yielding an instantaneous Nyquist RF bandwidth of **80 MHz**. Inflow throughput is $80\text{ M} \times 4\text{ B} = \mathbf{320\text{ MB/s}}$.
* **16 MSPS (Decimated Mode)**: Low-power decimated mode enabled via `DUMP_CTRL_16MSPS` (`0x00010000`). Inflow throughput is $16\text{ M} \times 4\text{ B} = \mathbf{64\text{ MB/s}}$.
* **Wi-Fi Modem Base Clock Note**: The Wi-Fi MAC sample dump engine inflow clock operates at either 80 MSPS or 20 MSPS depending on whether the 40 MHz channel filter and high-speed dump clock bit are selected in modem configuration.

### 2.4 Undocumented Dump Hardware Registers
The capture engine is controlled through a cluster of undocumented registers mapped into the system and Wi-Fi modem spaces:

| Register Macro | Physical Address | Bitfield Definition & Operational Role |
|---|---|---|
| `DUMP_CTRL_REG` | `0x60033D5C` | **Main Capture Control Register**<br>• Bit 31 (`0x80000000`, `DUMP_CTRL_RUN`): Master capture enable (`1` = active dump, `0` = stop).<br>• Bit 17 (`0x00020000`): Circular ring buffer mode (`1` = continuous circular wrap).<br>• Bit 16 (`0x00010000`): Decimation selector (`1` = 16 MSPS, `0` = 80 MSPS).<br>• Bit 14 (`0x00004000`): IQ input source selector (`0` = direct ADC).<br>• Bits `[13:0]`: Ring buffer length in sample pairs (`16384` pairs = `0x4000`).<br>*Canonical value: `0x00024000` (standby) / `0x80024000` (running).* |
| `DUMP_WRITE_INDEX_REG` | `0x60033D60` | **Hardware Write Pointer (Read-Only)**<br>• Bits `[13:0]`: Current write offset ($0 \dots 16383$) within the currently selected SRAM bank. Increments continuously as samples are written by the ADC. |
| `DUMP_CONFIG_REG` | `0x60033D90` | **Data Formatting & Routing Configuration**<br>• Value `0x000C2040`: Direct raw I/Q routing mode without AGC tagging. |
| `DUMP_BANK_SELECT_REG` | `0x600C101C` | **Physical SRAM Destination Bank Selector**<br>• Bits `[3:0]`: One-hot bank routing selector.<br>  - `0x1` (`1u << 0`): Route samples to physical Bank 0 (`0x3FCB0000`).<br>  - `0x2` (`1u << 1`): Route samples to physical Bank 1 (`0x3FCC0000`).<br>  - `0x4` (`1u << 2`): Route samples to physical Bank 2 (`0x3FCD0000`) *(Warning: Overlaps FreeRTOS Heap!)*.<br>  - `0x8` (`1u << 3`): Route samples to physical Bank 3 (`0x3FCE0000`) *(Warning: Overlaps ROM Data!)*. |

---

## 3. RF Synthesizer & Wideband Tuning (1.84 GHz – 2.79 GHz)

### 3.1 RF PLL Architecture
The ESP32-S3 RF synthesizer is an integrated LC Voltage-Controlled Oscillator (VCO) driven by a Fractional-N Phase-Locked Loop with a 24-bit Sigma-Delta Modulator (SDM) referenced to the external 40.000 MHz crystal oscillator:

$$\text{Carrier Frequency } f_{\text{LO}} = \text{step\_hz} \times \left(32 + \frac{\text{sdm\_val}}{65536}\right)$$

### 3.2 Dual Tuning Modes: Normal vs. 5/6 LO Mode
Standard Wi-Fi firmware only operates the PLL in Normal Mode with $\text{step\_hz} = 30\text{ MHz}$. However, internal clock generator block `I2C_CKGEN` (`0x65`) contains an undocumented divider bit that switches the feedback prescaler to 5/6 mode:

```
  Frequency Range           LO Mode        Step Size (step_hz)    CKGEN 0x65 Reg 0 Bit 4
  ──────────────────────    ───────────    ───────────────────    ──────────────────────
  2210 MHz – 2790 MHz       Normal Mode    30,000,000 Hz          0 (Bit 4 cleared)
  1841 MHz – 2209 MHz       5/6 LO Mode    25,000,000 Hz          1 (Bit 4 asserted, 0x10)
```

By asserting this 5/6 LO conversion bit, the operational frequency reaches down into the **13 cm amateur radio band (2.3–2.45 GHz)**, DECT (1.9 GHz), and PCS/cellular bands (1.85–1.99 GHz).

### 3.3 Synthesizer Math & Register Programming Sequence
To tune to target frequency $f_{\text{target}}$:
1. **Determine Mode**:
   - If $f_{\text{target}} < 2,210,000,000\text{ Hz}$, select `RADIO_LO_5_6THS` ($\text{step\_hz} = 25\text{ MHz}$).
   - Else, select `RADIO_LO_NORMAL` ($\text{step\_hz} = 30\text{ MHz}$).
2. **Compute Fractional Words**:
   $$\text{scaled} = \left\lfloor\frac{f_{\text{target}} \times 65536 + \text{step\_hz}/2}{\text{step\_hz}}\right\rfloor$$
   $$\text{sdm\_val} = \text{scaled} - (32 \times 65536)$$
   $$\text{effective\_lo} = \left\lfloor\frac{\text{step\_hz} \times \text{scaled} + 32768}{65536}\right\rfloor$$
3. **Write SDM Registers (`I2C_SDM` `0x63`)**:
   - Write register `0 = 0x07`
   - Write register `3 = (sdm_val >> 16) & 0xFF`
   - Write register `4 = (sdm_val >> 8) & 0xFF`
   - Write register `5 = sdm_val & 0xFF`
   - Write register `0 = 0x17` (Latches new SDM word)
4. **Trigger PLL Calibration (`I2C_RFPLL` `0x62`)**:
   - Acquire software owner in `RFPLL_OWNER_REG` (`0x6000E0C4`, bit 25 = 1).
   - Toggle calibration: `I2C_RFPLL` reg `0 = 0x40`, then `0x20`.
   - Poll `I2C_RFPLL` reg `7` bit 1 until calibrated (typically $< 100\text{ }\mu\text{s}$).

### 3.4 Switched Capacitor Trim Bank & Calibration Sweep
The integrated LC tank VCO uses a 9-bit binary-weighted capacitor trim bank ($0 \dots 511$, where code 0 has minimum capacitance / highest frequency and code 511 has maximum capacitance / lowest frequency).

* **Why an Exhaustive Sweep is Required**: Because process, voltage, and temperature (PVT) variations cause the VCO inductor and varactor characteristics to shift across wide frequency spans, closed-form formulas cannot predict the exact lock capacitor.
* **Algorithm**:
  1. Force manual capacitor mode: `analog_write_bits(I2C_RFPLL, 11, 0x40, 0x40)`.
  2. Sweep codes $0 \dots 511$. For each code:
     - Write bits `[7:0]` to `I2C_RFPLL` reg 1.
     - Write bit `[8]` to `I2C_RFPLL` reg 2 (bit 4).
     - Wait $20\text{ }\mu\text{s}$ for analog settling.
     - Read lock detector: `((analog_read(I2C_RFPLL, 12) >> 2) & 3) == 0`.
  3. Track all contiguous intervals where lock detector stays asserted.
  4. Program operational capacitor code to the **exact median** of the widest contiguous lock interval:
     $$\text{cap\_code} = \text{best\_start} + \left\lfloor\frac{\text{best\_length} - 1}{2}\right\rfloor$$

#### Measured Silicon Lock Windows (ESP32-S3 on MBCC-BK0)
| Target Frequency | LO Mode | Median Cap Code | Contiguous Lock Window | Window Width |
|---|---|---|---|---|
| **1850 MHz** | 5/6 LO | 368 | 363 .. 373 | 11 codes |
| **1900 MHz** | 5/6 LO | 314 | 310 .. 319 | 10 codes |
| **2000 MHz** | 5/6 LO | 220 | 215 .. 225 | 11 codes |
| **2412 MHz** (Ch 1) | Normal | 211 | 206 .. 216 | 11 codes |
| **2437 MHz** (Ch 6) | Normal | 194 | 190 .. 198 | 9 codes |
| **2440 MHz** (Nominal)| Normal | 191 | 187 .. 196 | 10 codes |
| **2484 MHz** (Ch 14)| Normal | 162 | 157 .. 167 | 11 codes |
| **2600 MHz** | Normal | 90 | 86 .. 95 | 10 codes |
| **2700 MHz** | Normal | 36 | 31 .. 41 | 11 codes |

---

## 4. Analog Front-End Gain Staging, Filtering & Baseband Power

The ESP32-S3 RF front-end features multi-stage programmable gain controlled via internal registers and the Peripheral Bus (`PBUS`):

```
Antenna ──► RF LNA (0x140) ──► Mixer ──► BB LPF (40MHz) ──► BB VGA (0x1F8) ──► Flash ADC
              ▲                                               ▲
              │                 PBUS Software Override        │
              └────────────── pbus_write(1, 2, rf) ───────────┘
                              pbus_write(0, 1, bb)
```

### 4.1 Baseband Enable (`BB_EN`) & Power Rail Safety
* **Register**: `BB_ENABLE_REG` (`0x6002600C`).
* **Bit 1 (`BB_EN`)**: Active-high Baseband Power Enable.
  > [!CAUTION]
  > **Floating ADC Trap**: If Bit 1 of `BB_ENABLE_REG` is cleared (`& ~2u`), baseband receive mixers and active low-pass filters are completely powered off. The ADCs continue to sample, but their inputs float, digitizing internal 240 MHz digital clock crosstalk, CPU switching noise, and DC rail hash (the "artifacts on the waterfall").
  > **Invariant**: Bit 1 **must** be explicitly asserted (`| 2u`) during radio initialization and after all frequency retuning events.
* **Bits `[3:2]`**: Baseband filter width (`0x4` = 40 MHz channel bandwidth).
* **Bit 28**: MAC baseband clock gate enable (`0x10000000`).

### 4.2 Analog Channel Width & RC Low-Pass Filter
* **`FE_WIDTH_REG` (`0x60006100`)**: Bits `[21:16]` set analog channel filter bandwidth. Configured with `0x00120000` to select 40 MHz wideband reception.
* **`I2C_BB_FILTER` (`0x67`)**: Internal analog active RC filter blocks. Writing `0` to registers 6 and 7 configures maximum analog corner bandwidth (40 MHz baseband).

### 4.3 PBUS Software Override & Manual Gain Staging
Automatic Gain Control (AGC) in Wi-Fi mode rapidly hunts for packet preambles, causing chaotic gain jumping in SDR applications. To lock gain:
1. **Disable Wi-Fi AGC**:
   - `AGC_CTRL_REG` (`0x6001C01C`): Set bits `[22:16]` to `0x7F`.
   - `AGC_DISABLE_REG` (`0x6001C034`): Assert bit 7 (`0x80`).
   - `AGC_RX_FORCE_REG` (`0x6001C080`): Assert bit 0 (`0x01`).
2. **PBUS Ownership Release Trap**:
   - `PBUS_CTRL_REG` (`0x60006104`) bit 0 controls PBUS mastership: `0` = Hardware AGC ownership, `1` = Software manual ownership.
   - If software permanently asserts bit 0, hardware AGC cannot translate gain indices into hardware registers.
   - **Correct Procedure**:
     1. Release PBUS: `REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) & ~1u)`.
     2. Write target gain index ($0 \dots 63$) to `AGC_GAIN_FORCE_REG` (`0x6001C02C`, bits `[30:24]`, assert bit 23).
     3. Force status update: `REG_WRITE(PBUS_STATUS_REG, REG_READ(PBUS_STATUS_REG) | 0xC000u)`.
     4. Wait $100\text{ }\mu\text{s}$ for analog bias to settle.
     5. Read back calibrated codes: `bb = (REG_READ(PBUS_BB_GAIN_REG) >> 9) & 0x1FF`, `rf = (REG_READ(PBUS_RF_GAIN_REG) >> 18) & 0x1FF`.
     6. Retake software PBUS ownership: `REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) | 1u)`.
     7. Explicitly write power stages:
        - `pbus_write(4, 1, 0)`: Disable TX power amp.
        - `pbus_write(5, 1, 0)`: Disable TX driver.
        - `pbus_write(0, 1, 0x184)`: RX bias enable.
        - `pbus_write(1, 1, 0x189)`: RX mixer bias enable.
        - `pbus_write(1, 2, rf)`: Commit RF LNA gain stage.
        - `pbus_write(0, 1, bb)`: Commit Baseband VGA gain stage.

### 4.4 Hardware AGC Search Tree & Monotonic Gain Mapping
Crucially, the 64 codes ($0 \dots 63$) in `AGC_GAIN_FORCE_REG` are **not** organized as a linear gain slider. The internal Wi-Fi modem firmware structures these indices as an 802.11 AGC preamble search tree:
- **RF LNA**: Steps between coarse settings (`0, 64, 128, 192, 256, 320`) and fine settings (`32, 96, 160, 224, 288, 352`).
- **Baseband VGA**: Switches non-monotonically between discrete bias stages (`0x184`, `0x18E`, `0x1A0`, `0x1D2`, `0x1E8`, `0x1EE`, `0x1F2`, `0x1F8`).

Sweeping index $0 \dots 63$ naively causes periodic dips and jumps. For SDR use cases (such as RTL-TCP and SDR++), the host daemon maps the 29 standard R820T client gain steps ($0.0 \dots 49.6\text{ dB}$) through a calibrated lookup table (`s_r820t_to_esp_gain`) to ensure strictly monotonic RF power scaling.

---

## 5. Transmit (TX) & Carrier Generation Capabilities

While WiFiSDR is optimized as a high-bandwidth 80 MSPS receive front-end, the ESP32-S3 silicon possesses distinct transmit capabilities across both RF and digital domains:

### 5.1 RF Continuous Wave (CW) & Single-Carrier Test Transmission
In factory testing (`librftest.a` / `EspRFTestTool`), the ESP32-S3 can emit an unmodulated single-carrier test tone:
* **Mechanism**: The Wi-Fi transmitter is enabled with packet framing disabled, forcing the internal TX mixer to modulate DC (`I = max, Q = 0`).
* **Registers**:
  - `pbus_write(4, 1, tx_power)`: Enables physical RF Power Amplifier (PA).
  - `pbus_write(5, 1, tx_drv)`: Enables TX driver amplifier.
  - Setting modem register `0x6001C080` bit 1 forces continuous TX mode (`TX_FORCE`).
* **Output Power**: Up to $+20\text{ dBm}$ (100 mW) on 2.4 GHz channels.
* **Use Cases**: Carrier verification, antenna SWR matching, power amplifier calibration, and harmonic measurement.

### 5.2 Polar Modulation Transceiver (`esp32-sdr-trx`)
Because the ESP32-S3 lacks a high-speed digital-to-analog converter (DAC) input path to stream arbitrary wideband I/Q waveforms into the TX mixer, projects like Jochen Hammes' `esp32-sdr-trx` implement **software-steered polar modulation**:
* **Phase / Frequency Modulation**:
  The host decomposes an analytic audio signal into amplitude $A(t)$ and phase $\phi(t)$. The derivative $\frac{d\phi}{dt}$ represents instantaneous frequency deviation.
  The host streams frequency deviation words to the ESP32-S3 at $\sim 40,000\text{ updates/sec}$, which updates the 24-bit SDM word in `I2C_SDM` (`0x63`).
* **Amplitude Modulation**:
  Simultaneously, the envelope $A(t)$ is modulated by dynamically writing `AGC_GAIN_FORCE_REG` or `PBUS_RF_GAIN_REG` in fine $\sim 0.28\text{ dB}$ steps.
* **Supported Modes**: Narrowband FM (NFM), Single Sideband (USB/LSB voice), CW Morse code, and RTTY in the 2320–2450 MHz amateur band.
* **Thermal Drift Compensation**: High-rate transmission causes internal die heating ($+15^\circ\text{C}$ to $+30^\circ\text{C}$), pulling the crystal frequency by several kilohertz. A predictive feedback model driven by the ESP32 internal temperature sensor (`temperature_sensor_get_celsius()`) applies compensating offsets to the SDM register.

### 5.3 Digital High-Speed Parallel SIMD Streaming (`wur.gpio_out`)
To stream raw data off-chip at rates exceeding standard SPI/I2S/USB interfaces (up to **200 MB/s** sustained):
* **Dedicated GPIO Instructions**: The Xtensa instruction `wur.gpio_out \reg` (Write User Register) writes a register directly to dedicated CPU output lines in a **single processor clock cycle** ($4.16\text{ ns}$ at 240 MHz).
* **Dual-Core 16-Bit Parallel Bus**:
  - **Core 0** drives 8 pins (Lane 0): GPIO `4, 5, 6, 7, 15, 16, 17, 18`.
  - **Core 1** drives 8 pins (Lane 1): GPIO `3, 46, 9, 10, 11, 12, 13, 14`.
* **Xtensa PIE Vector Bit Packing & Bus Whitening**:
  Each core uses 128-bit vector instructions (`ee.vld.128.ip`, `ee.vadds.s32`, `ee.vunzip.16`, `ee.vunzip.8`) and zero-overhead hardware loops (`wsr.lcount`) to apply a 20-bit bus-whitening offset (`+0x000556AA`) and pack 16 10-bit IQ pairs into 40 bytes.
* **Cycle-Exact Output Cadence**:
  40 bytes are emitted in exactly **95 CPU cycles**, holding bytes `0..38` for **2 clock cycles** ($120\text{ MHz}$ byte rate per lane) and byte `39` for 17 cycles (18 on the first group of a $\ge 3$-group fragment), providing $2 \times 120\text{ MB/s} = 240\text{ MB/s}$ peak raw bus bandwidth.

---

## 6. Comprehensive Test & Diagnostic Modes

The WiFiSDR system includes built-in test pattern generators implemented across both ESP32 firmware and FPGA PL gateware for end-to-end verification without live over-the-air signals:

```
  Test Mode ID      Source      Description                              Verification Purpose
  ────────────      ──────      ─────────────────────────────────        ────────────────────────────────────
  Mode 0            ESP32 / PL  Monotonic Ramp Counter                   Exact sample order & dropped sample check
  Mode 1            PL Gateware Quadrature DDS Complex Tone (CW)         SDR++ waterfall sharpness & FFT test
  Mode 2            PL Gateware Galois LFSR PRBS Noise                   Gaussian noise floor & AGC linearity
  Mode 3            ESP32       Raw Counter Stream                       Firmware SIMD packing validation
  Mode 4            ESP32       Framed Ramp Pattern                      Inter-lane ping-pong alignment
  WALK_PINS         ESP32       Walking-One Static GPIO Sweep            Physical header pin continuity & soldering
```

### 6.1 Mode Details
1. **Monotonic Counter (Mode 0)**:
   - $I$ channel increments monotonically: $0, 1, 2, 3 \dots 65535$.
   - $Q$ channel decrements monotonically: $65535, 65534 \dots 0$.
   - Validated on host via [`scripts/verify_capture.py`](../scripts/verify_capture.py): verifies that every single 16-bit word is contiguous and sequential with zero drops.
2. **Quadrature DDS Complex Tone (Mode 1)**:
   - Numerically Controlled Oscillator (NCO) reading a 64-entry 16-bit sine/cosine lookup table ($\text{Amplitude } \pm 24000$).
   - Generates a pure $+1.25\text{ MHz}$ or $+2.5\text{ MHz}$ complex analytic signal ($e^{j\omega t}$).
   - Displays as a razor-sharp single carrier line in SDR++ or GQRX with $> 60\text{ dB}$ opposite-sideband suppression, verifying correct $I/Q$ channel pairing.
3. **PRBS Pseudo-Random Noise (Mode 2)**:
   - 16-bit Galois Linear Feedback Shift Register (LFSR) seeded with `0xACE1` ($I$) and `0x1337` ($Q$).
   - Generates a flat, broadband pseudo-random noise floor across the entire selected decimation bandwidth.
4. **Walking-One Pin Test (`CAPTURE_MODE_WALK_PINS`)**:
   - Rotates a single active-high bit across all 16 parallel GPIO pins every 100 ms ($1 \ll 0 \dots 1 \ll 15$, then `0xFFFF`, then `0x0000`).
   - Inspected on MicroZed via `wifisdr-ctl --status` (register `0x10`, `RAW_PINS`) to verify physical continuity of all MBCC-BK0 carrier board traces.

---

## 7. Silicon Quirks, Invariants & Failure Modes

Over the course of developing WiFiSDR, multiple undocumented silicon quirks and system failure modes were discovered and cataloged:

### 7.1 Internal SRAM Bank Contention (The "FreeRTOS Crash Trap")
* **Symptom**: Spurious CPU resets with `rst:0xc (RTC_SW_CPU_RST)` or `Guru Meditation Error: Core 0 panic'ed (LoadProhibited)`.
* **Root Cause**:
  The ESP32-S3 address space maps internal SRAM into consecutive 64 KiB banks:
  - Bank 0: `0x3FCB0000`
  - Bank 1: `0x3FCC0000`
  - Bank 2: `0x3FCD0000`
  - Bank 3: `0x3FCE0000`
  In ESP-IDF, Bank 2 and Bank 3 overlap directly with the FreeRTOS heap allocator, task stacks, and ESP-IDF ROM data (`0x3FCED710`). Selecting Bank 2 or 3 in `DUMP_BANK_SELECT_REG` causes the hardware ADC DMA writer to overwrite active FreeRTOS data structures at 320 MB/s.
* **Mandatory Invariant**:
  - **Only Banks 0 and 1 are ever selected** by `DUMP_BANK_SELECT_REG`.
  - The capture memory region is explicitly reserved from the heap via `SOC_RESERVE_MEMORY_REGION(0x3FCB0000, 0x3FCD0000, capture_sram)`.
  - Core 0 reads exclusively from Bank 0; Core 1 reads exclusively from Bank 1.

### 7.2 Zero-IF DC Offset & Waterfall Notch/Divot Dynamics
* **Symptom**: A massive $+25\text{ dB}$ to $+30\text{ dB}$ carrier spike in the center of the SDR waterfall, or a deep crater/divot when filtered.
* **Mechanism**: Direct-conversion (zero-IF) architectures mix the RF signal directly to 0 Hz baseband. Imperfect LO-to-RF isolation causes the LO to self-mix with itself, creating a significant static DC bias.
* **Why Standard High-Pass Filters Fail**:
  Applying a standard single-pole high-pass IIR filter with $f_c \approx 25\text{ kHz}$ notches out a 50 kHz swath across ~40 FFT bins in a 2048-point FFT at 2.5 MSPS. This creates a prominent, hollow "divot" crater in the waterfall.
* **Correct Solution**:
  Use an **ultra-narrow Exponential Moving Average (EMA) DC subtractor** ($f_c \approx 12\text{ Hz}$ at 2.5 MSPS, Shift 15, $\tau \approx 13.1\text{ ms}$) when preserving narrow DC tones, or a rate-adaptive 32-bit Q14 high-pass filter ($f_c \approx 25\text{ kHz}$) combined with first-order noise-shaping quantization when suppressing the direct-conversion $\pm 20\text{ kHz}$ homodyne $1/f$ flicker mound.

### 7.3 High-Rate Scroll Retune Storms
* **Symptom**: Rapid mouse-wheel scrolling across frequencies in SDR++ causes the ESP32 to freeze, disconnect, or fail to achieve PLL lock.
* **Root Cause**: The 512-code capacitor trim sweep takes $10 \dots 15\text{ ms}$ per retune. An SDR GUI issuing 50 tuning commands per second floods the ESP32 UART RX FIFO, interrupting the lock loop.
* **Solution**: `rtl_tcp_server` implements a **50 ms asynchronous debounce delay window** (`esp32_tuner_worker`). Intermediate scroll ticks coalesce seamlessly into the latest frequency, and the physical RF PLL is retuned only once scrolling pauses.

### 7.4 Baseband Physical Sampling Clock Rate (60.000 MSPS vs 80 MSPS)
* **Symptom**: In SDR++, audio and waterfall playback stutter heavily with cyclic periods of silence whose duration scales directly with selected bandwidth.
* **Empirical Rate Discovery**:
  - In synthetic `CAPTURE_MODE_FRAMED_RAMP` paced by CPU cycle counting (46,080 cycles/unit), the dual-lane parallel bus delivers **80.31 MSPS** with zero framing errors, proving the 16-pin GPIO bus and PL depacker easily sustain $>80$ MSPS.
  - However, in `CAPTURE_MODE_LIVE_RADIO`, the internal hardware ADC dump engine runs autonomously locked to the 40 MHz crystal clock: exactly $40.000\text{ MHz} \times 1.5 = \mathbf{60.000\text{ MSPS}}$.
  - Measured over 5,000 live frames (76.8 million samples), transmission took exactly 1.277 seconds, confirming $60.14\text{ MSPS}$ (256.0 µs per 15,360-sample unit).
* **The 25% Starvation Deficit**:
  - When `rtl_tcp_server` assumed an 80 MSPS base rate and configured power-of-two decimation ($M = 32$ for 2.5 MSPS, $M = 8$ for 10 MSPS, $M = 4$ for 20 MSPS), the actual physical stream emitted from 60 MSPS was:
    - 2.5 MSPS requested: $60 / 32 = \mathbf{1.875\text{ MSPS}}$ (a **25% sample starvation deficit**).
    - 10 MSPS requested: $60 / 8 = \mathbf{7.50\text{ MSPS}}$ (a **25% sample starvation deficit**).
    - 20 MSPS requested: $60 / 4 = \mathbf{15.00\text{ MSPS}}$ (a **25% sample starvation deficit**, 5 MSPS deficit!).
  - Because SDR clients consume samples at the nominal rate of the selected bandwidth, client ring buffers drained faster than the stream replenished, causing severe cyclical stuttering.
* **Mathematical Harmony**:
  - Every standard SDR rate is an exact integer factor of the 60.000 MHz physical baseband clock:
    - $20.0\text{ MSPS} \rightarrow 3\times$ ($60 / 3 = 20.000\text{ MSPS}$, 0.00% error)
    - $10.0\text{ MSPS} \rightarrow 6\times$ ($60 / 6 = 10.000\text{ MSPS}$, 0.00% error)
    - $5.0\text{ MSPS}  \rightarrow 12\times$ ($60 / 12 = 5.000\text{ MSPS}$, 0.00% error)
    - $2.5\text{ MSPS}  \rightarrow 24\times$ ($60 / 24 = 2.500\text{ MSPS}$, 0.00% error)
    - $2.0\text{ MSPS}  \rightarrow 30\times$ ($60 / 30 = 2.000\text{ MSPS}$, 0.00% error)
    - $1.0\text{ MSPS}  \rightarrow 60\times$ ($60 / 60 = 1.000\text{ MSPS}$, 0.00% error)
  - Upgrading `wifisdr_decimator.v` with a Q16 reciprocal multiplier enables exact arbitrary integer decimation ($1..64$), delivering 100.0% throughput ratio and completely eliminating audio stuttering.

### 7.5 Fast PLL Tracking & Noise-Shaped DC Offset Elimination
* **Symptom**: Rapid mouse-wheel scrolling in SDR++ causes streaming freezes and audio stuttering; waterfall shows a persistent +25 dB DC spike in the center of the display that washes out dynamic range.
* **Root Causes**:
  1. **35 ms Full Sweep Stalls**: Every frequency tune in `radio.c` swept all 512 capacitor trim codes ($0 \dots 511$) with a $20\ \mu\text{s}$ delay per code. This stalled Core 0 and Core 1 for ~35 ms per retune, starving client TCP buffers during scrolling.
  2. **False Scroll Wakeups**: `pthread_cond_timedwait` in `rtl_tcp_server.c` woke up immediately on every scroll tick rather than waiting for scrolling to pause.
  3. **Integer Truncation Bias**: In `((yi + 2) >> 2) + 128`, negative integer truncation produced a mean unsigned output of `128.12` instead of `128.00`. In a 2048-point FFT, a residual scalar DC offset of just $0.12$ counts coherently accumulates into a $+25\text{ dB}$ center spike.
* **Solutions**:
  1. **Fast PLL Tracking Window**: `radio_set_frequency` performs a fast local search ($\pm 16$ codes around the last known lock capacitor) in $< 700\ \mu\text{s}$ (a **50x speedup**), seamlessly falling back to full 512 sweep only on major band changes.
  2. **Quiet-Time Scroll Debouncing**: The tuner worker waits until 50 ms of consecutive quiet time has elapsed before issuing the `FREQ` command to the radio.
  3. **First-Order Noise-Shaping Error Feedback**: Adding error diffusion $err_i = val_i - ((v_i - 128) \ll 2)$ mathematically forces the mean unsigned output to exactly $128.000$, flattening the center passband profile to $+1.1\text{ dB}$ of the noise floor without carving a divet.

### 7.6 Two's Complement Zero-Crossing SSO Ground Bounce, SIMD Bus Whitening (`+0x000556AA`), & SRAM0/SRAM1 Instruction Bank Isolation
* **Symptom**: In `CAPTURE_MODE_LIVE_RADIO`, two subtle hardware-level issues caused periodic unit drops (`Lost > 0`, `L1 Framing > 0`) and occasional Zynq MMCM unlock (`stat_pll_locked = 0`) at high RF/BB gain (`GAIN 48`):
  1. **Instruction Fetch SRAM1 Bank Collision & FreeRTOS 100 Hz Tick ISR**:
     - ESP32-S3 Internal SRAM0 (`0x40370000..0x40377FFF`) is a dedicated 32 KiB instruction-only bank, whereas SRAM1 (`0x40378000..0x4037FFFF`) is a single-ported 32 KiB instruction/data bank.
     - Using `.balign 4096` on `transmit_lane1` caused GNU `ld` to align the entire `.iram0.text` output section to `0x40375000`, pushing the tail of `transmit_lane0` (`0x40377A40..0x40378132`) across the `0x40378000` boundary into SRAM1. Furthermore, unmasking interrupts (`wsr.ps`) between units inside `run_alternating_lane` allowed the 100 Hz FreeRTOS `systimer` tick ISR to execute from `.iram0.text` (SRAM1) on the idle core while the active core was executing `transmit_lane1` in SRAM1, stalling the 1-cycle-per-instruction transmit schedule by 1–2 CPU cycles (`L1 Framing = 46` errors per `0.46 s`).
     - **Fix**: Keep `transmit_lane0` 100% inside SRAM0 (`0x40376E00..0x4037751E < 0x40378000`) and `transmit_lane1` 100% inside SRAM1 (`0x40378000..0x4037871E >= 0x40378000`), leave `capture.c` in Flash (ICache), and wrap the entire `for (unsigned unit = 0; s_streaming_active; unit++)` loop in `run_alternating_lane` with `rsil 15` / `wsr.ps`.
  2. **Two's Complement Sign-Extension Simultaneous Switching Output (SSO) Ground Bounce**:
     - Live 10-bit signed ADC samples toggle continuously across the zero crossing (`-1 = 0x3FF = 11_1111_1111` $\leftrightarrow$ `0 = 0x000 = 00_0000_0000`), flipping all 10 bits of $I$ and all 10 bits of $Q$ simultaneously at 120 MHz.
     - At default `GPIO_DRIVE_CAP_3` (40 mA), all 8 pins of a lane switching `0xFF <-> 0x00` simultaneously injected $dI/dt$ ground bounce into the ESP32-S3 VDD3P3_RTC/CPU ground plane, coupling phase jitter onto the 20 MHz forwarded reference clock (`GPIO 41`) and unlocking the Zynq MMCM (`CLKFBOUT_MULT_F = 60`).
     - **Fix**:
       - Set the 16 parallel data GPIOs to `GPIO_DRIVE_CAP_1` (10 mA slew-controlled drive) while keeping `GPIO 41` (20 MHz clock) at `GPIO_DRIVE_CAP_3` (40 mA).
       - Add a 4-cycle SIMD 20-bit bus-whitening offset (`+0x000556AA`, i.e., $I + 682 = \text{0b10\_1010\_1010}$, $Q + 341 = \text{0b01\_0101\_0101}$) via `ee.vadds.s32 q0..q3, q0..q3, q6` in `transmit_impl.inc`, and subtract `20'h556AA` losslessly in `wifisdr_axis_top.v`. This maps small signals around `0` to complementary alternating checkerboards (4 ones and 4 zeros per byte) and staggers power-of-2 carry boundaries between $I$ and $Q$, achieving **100.0% error-free frame reception (`5,231 fps`, `Lost=0`, `Framing=0`, `MMCM LOCKED`)** across all gain settings (`GAIN 0` through `GAIN 63`).

---

## 8. Summary Register Reference Map

| Register / Block | Physical Address | Description / Role |
|---|---|---|
| **`DUMP_CTRL_REG`** | `0x60033D5C` | Master baseband ADC dump enable, circular mode, sample rate |
| **`DUMP_WRITE_INDEX_REG`**| `0x60033D60` | Hardware read-only write pointer ($0 \dots 16383$) within SRAM ring |
| **`DUMP_CONFIG_REG`** | `0x60033D90` | Dump engine configuration word (`0x000C2040` for raw IQ) |
| **`DUMP_BANK_SELECT_REG`**| `0x600C101C` | Routes dump engine to SRAM Bank 0 (`0x1`) or Bank 1 (`0x2`) |
| **`RFPLL_OWNER_REG`** | `0x6000E0C4` | Bit 25 enables software manual ownership of RFPLL |
| **`BB_ENABLE_REG`** | `0x6002600C` | Bit 1: Baseband Power (`BB_EN`), Bits `[3:2]`: Filter Width |
| **`FE_WIDTH_REG`** | `0x60006100` | Bits `[21:16]`: Front-end analog channel bandwidth (40 MHz) |
| **`PBUS_CTRL_REG`** | `0x60006104` | Bit 0: PBUS Mastership (`0` = AGC, `1` = Software Manual) |
| **`PBUS_STATUS_REG`** | `0x60006110` | Bit 31: PBUS Busy, Bits `[15:14]`: RX Force |
| **`PBUS_BB_GAIN_REG`** | `0x60006118` | Bits `[17:9]`: Current physical baseband VGA gain code |
| **`PBUS_RF_GAIN_REG`** | `0x6000611C` | Bits `[26:18]`: Current physical RF LNA gain code |
| **`AGC_CTRL_REG`** | `0x6001C01C` | Bits `[22:16]`: Wi-Fi AGC loop configuration override |
| **`AGC_GAIN_FORCE_REG`**| `0x6001C02C` | Bits `[30:24]`: Forced AGC gain index ($0 \dots 63$), Bit 23: Force enable |
| **`AGC_DISABLE_REG`** | `0x6001C034` | Bit 7: Hardware Wi-Fi AGC disable |
| **`AGC_RX_FORCE_REG`** | `0x6001C080` | Bit 0: Force RX mode, Bit 1: Force TX mode |
| **`I2C_RFPLL` (`0x62`)** | `regi2c 0x62` | RF PLL divider, calibration trigger, 9-bit capacitor trim bank |
| **`I2C_SDM` (`0x63`)** | `regi2c 0x63` | 24-bit Fractional-N Sigma-Delta Modulator tuning words |
| **`I2C_CKGEN` (`0x65`)** | `regi2c 0x65` | Reg 0 Bit 4: Undocumented 5/6 LO conversion mode (< 2.21 GHz) |
| **`I2C_BB_FILTER` (`0x67`)**| `regi2c 0x67` | Regs 6, 7: Baseband active RC low-pass corner filter |
