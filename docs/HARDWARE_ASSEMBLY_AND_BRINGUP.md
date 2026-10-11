# Hardware Assembly & First Boot Bring-up Guide

This document describes the physical wiring, jumper configuration, power-up sequence, and remote SSH verification procedure for the assembled **WiFiSDR** hardware stack.

---

## 1. Safety Checks & Jumper Settings

### MicroZed I/O Bank Voltage (`VCCO_34`):
> [!CAUTION]
> MicroZed PL I/O banks support configurable voltages (1.8V, 2.5V, 3.3V).
> The ESP32-S3 GPIO outputs operate at **3.3V (`LVCMOS33`)**.
> You **MUST** ensure the Bank 34 jumper on the MBCC-BK0 carrier board is set to **3.3V**. Connecting 3.3V signals to a bank configured for 1.8V will permanently damage the Zynq-7000 FPGA I/O buffers!

* **MBCC-BK0 Bank 34 Jumper**: Set to **3.3V** (`LVCMOS33`).

### MicroZed Boot Mode Jumpers (`JP1`, `JP2`, `JP3`):
To boot from the MicroSD card, set the three jumpers on the MicroZed SOM as follows:

| Jumper | Setting | Zynq MIO Boot Mode Pin |
|---|---|---|
| **JP1** | **1-2** (GND) | MIO[4] = Low |
| **JP2** | **2-3** (3.3V) | MIO[5] = High |
| **JP3** | **2-3** (3.3V) | MIO[3] = High |

*(Pattern: **`1-2, 2-3, 2-3`** selects MicroSD card boot).*

---

## 2. Physical Interconnect: ESP32-S3 to MBCC-BK0 Header J5

Connect the ESP32-S3 development board to the MicroZed MBCC-BK0 breakout card on **Header J5** (Bank 34). Keep jumper wires short (< 10 cm / 4 in) to preserve signal integrity at 240 Mbps.

### Pinout Mapping Table:

| Signal Name | ESP32-S3 Pin | MBCC-BK0 Header J5 Pin | Zynq Package Pin | Zynq Function |
|---|---|---|---|---|
| **Forwarded Clock** | **GPIO 41** | **J5.3** | **`U18`** | `IO_L12P_T1_MRCC_34` (Master Reference Clock) |
| **Lane 0, Bit 0** | GPIO 4 | J5.4 | `U19` | `IO_L12N_T1_MRCC_34` |
| **Lane 0, Bit 1** | GPIO 5 | J5.5 | `T14` | `IO_L5P_T0_34` |
| **Lane 0, Bit 2** | GPIO 6 | J5.6 | `T15` | `IO_L5N_T0_34` |
| **Lane 0, Bit 3** | GPIO 7 | J5.7 | `P14` | `IO_L6P_T0_34` |
| **Lane 0, Bit 4** | GPIO 15 | J5.8 | `R14` | `IO_L6N_T0_VREF_34` |
| **Lane 0, Bit 5** | GPIO 16 | J5.9 | `N15` | `IO_L8P_T1_34` |
| **Lane 0, Bit 6** | GPIO 17 | J5.10 | `N16` | `IO_L8N_T1_34` |
| **Lane 0, Bit 7** | GPIO 18 | J5.11 | `P15` | `IO_L10P_T1_34` |
| **Lane 1, Bit 0** | GPIO 3 | J5.12 | `P16` | `IO_L10N_T1_34` |
| **Lane 1, Bit 1** | GPIO 46 | J5.13 | `V15` | `IO_L11P_T1_SRCC_34` |
| **Lane 1, Bit 2** | GPIO 9 | J5.14 | `W15` | `IO_L11N_T1_SRCC_34` |
| **Lane 1, Bit 3** | GPIO 10 | J5.15 | `T16` | `IO_L9P_T1_DQS_34` |
| **Lane 1, Bit 4** | GPIO 11 | J5.16 | `U17` | `IO_L9N_T1_DQS_34` |
| **Lane 1, Bit 5** | GPIO 12 | J5.17 | `V16` | `IO_L7P_T1_34` |
| **Lane 1, Bit 6** | GPIO 13 | J5.18 | `W16` | `IO_L7N_T1_34` |
| **Lane 1, Bit 7** | GPIO 14 | J5.19 | `R16` | `IO_L4P_T0_34` |
| **UART TX (MZ -> ESP)**| GPIO 44 (RX) | J5.21 | **`U14`** | `IO_L11P_T1_SRCC_34` (`L11P_T1_34`) |
| **UART RX (ESP -> MZ)**| GPIO 43 (TX) | J5.22 | **`U15`** | `IO_L11N_T1_SRCC_34` (`L11N_T1_34`) |
| **ESP Reset (`CHIP_PU`)**| **EN / RST** | J5.20 | **`U13`** | `IO_L3P_T0_DQS_34` (`L3P_T0_34`) (PL Hardware Reset Control) |
| **ESP Boot (`BOOT`)**   | **GPIO 0**   | J5.19 | **`V13`** | `IO_L3N_T0_DQS_34` (`L3N_T0_34`) (ROM Bootloader Strapping) |
| **Common Ground** | **GND** | **J5.1 or J5.2** | **GND** | Digital Ground Reference |

> [!IMPORTANT]
> Always ensure a solid **Common Ground (`GND`)** connection between the ESP32 and the MicroZed.

---

## 3. Power-On & First Boot Sequence

1. **Insert MicroSD Card**:
   Insert the card populated via `./os/scripts/populate_sdcard.sh` into the MicroZed MicroSD slot (underside of the SOM).
2. **Connect Ethernet**:
   Connect a Cat5e or Cat6 Ethernet cable from the MicroZed RJ45 jack to your network router, switch, or host PC.
3. **Connect Power**:
   Connect a 5V 2A+ Micro-USB cable to the MicroZed USB power/UART port (`J2`).
4. **Observe LEDs**:
   * **D1 (Green)**: MicroZed PS Power Good turns ON immediately.
   * **D2 (Blue / Green)**: MicroZed PL Done turns ON once the FSBL loads `BOOT.BIN` and programs the FPGA bitstream (~1 second).

---

## 4. Establishing Remote Connection over SSH

### IP Address Discovery & Target Verification:
The MicroZed is configured with a persistent hardware MAC `00:0a:35:a0:f2:b8`.
On bring-up, it acquires a DHCP address:
```bash
# Verified target IP on local network:
192.168.1.217
```
*(Fallback static IP if DHCP is unavailable: `192.168.1.100`).*

### SSH Login:
Connect via SSH using Dropbear:
```bash
# Direct SSH (disabling weak crypto warnings on modern OpenSSH 10+):
ssh -o IgnoreUnknown=WarnWeakCrypto -o WarnWeakCrypto=no root@192.168.1.217

# Or use the convenience helper script:
./scripts/zed_ssh.sh
```
* **Default Username**: `root`
* **Default Password**: `root`

### Host Command Utilities:
* [`scripts/esp_ctl.py`](file:///home/benland100/Desktop/wifisdr/scripts/esp_ctl.py): Interactive control over ESP32 USB-Serial-JTAG (`/dev/ttyACM0`).
* [`scripts/zed_run.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_run.py): Automated remote execution over SSH (with `-o WarnWeakCrypto=no`) and serial (`/dev/ttyUSB0`) fallback.
* [`scripts/zed_ssh.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_ssh.sh): Interactive SSH connection helper with automatic credential passing and `WarnWeakCrypto=no`.

---

## 5. Target Sanity Check & Self-Test

Once logged into the MicroZed Linux terminal, run the installed diagnostic suite:

```bash
# 1. Run automated self-test across all pattern modes:
wifisdr-diag

# 2. Inspect PL status registers and hardware reset line:
wifisdr-ctl --status

# 3. Test hardware reset pulse to the ESP32:
wifisdr-ctl --esp-reset

# 4. Verify DMA ring buffer operation:
wifisdr-capture --count 50 --verify
```

---

## 6. Forwarded Clock (20 MHz) Signal Integrity & Drive Tuning

* **Signal Characterization**:
  * Forwarded master clock source: ESP32-S3 I2S0 MCLK generator (XTAL 40 MHz / 2 = 20.000 MHz).
  * Output Pad: GPIO 41 routed to MicroZed Bank 34 MRCC pin `U18` via MBCC-BK0 Header J5 Pin 33.
  * Default ESP-IDF Drive Strength (`Drive 1`, ~10 mA): On unsoldered breadboard jumper wires (high stray capacitance and probe loading), the 20 MHz square wave can be filtered into a triangle/sinusoidal waveform.
  * **Tuned Output Configuration** (`esp32/main/clock_out.c`):
    * Configured IO MUX register `PERIPHS_IO_MUX_GPIO0_U + (4 * 41)` with maximum drive strength (`3u << FUN_DRV_S`, ~40 mA output buffer).
    * Provides rapid edge slew rates (< 2.5 ns) to reliably trigger the Zynq-7000 `IBUFG` input threshold even under jumper wire capacitance.
* **Hardware Wiring & Grounding**:
  * Because breadboard and loose jumper wires are susceptible to intermittent pin disconnects, the clock wire (`GPIO 41` to `U18`) and signal ground return must maintain solid physical seating.
  * When probing with an oscilloscope, a 10x high-impedance probe with a short ground clip directly at the MBCC header is required to avoid probe capacitance loading the clock line or disturbing the MMCM PLL lock.

---

## 7. Diagnostic Suite: Monotonic Ramp Failure Root-Cause Analysis

In Step 10 diagnostics, `wifisdr-diag` reported `Monotonic Ramp Test: [FAIL]` (50 violations in 50 frames) while CW Sinusoid and PRBS tests passed. Investigation revealed three complementary root causes:

1. **Missing `TREADY` Flow Control in HDL (`wifisdr_test_pattern.v`)**:
   * The synthetic test generator does not observe `m_axis_tready`.
   * When the AXI DMA engine completes a descriptor and switches to the next Scatter-Gather BD, or when Zynq DDR3 memory controller performs periodic auto-refresh (every 7.8 µs), `m_axis_tready` deasserts.
   * Because `wifisdr_test_pattern` generated samples unconditionally at 120 MHz (`rate_div = 0`), samples produced while `tready = 0` were dropped at the AXI-Stream boundary, causing jump discontinuities in the received sample stream.
2. **Software Diagnostic vs. HDL Frame Format Mismatch (`wifisdr_diag.c`)**:
   * `wifisdr_diag.c` was authored against the software mock implementation in `dma_ring.c`, which simulated a 4-byte header (`buf + 4`), a 4-byte trailer (`len - 8`), and a 12-bit sawtooth counter (`diff_i != -4095 && diff_i != 0`).
   * The physical FPGA streaming pipeline emits **raw 32-bit IQ sample pairs** without headers or trailers, and implements a full **16-bit monotonic counter** (`r_counter_i <= r_counter_i + 1'b1`).
   * Skipping 4 bytes in physical mode misaligned sample boundaries, causing false monotonicity errors.
3. **Data Rate Throttling**:
   * Running synthetic ramp mode at `rate_div = 0` attempts an unthrottled 120 MSPS (480 MB/s), exceeding sustained unbuffered DMA bandwidth. Throttling via `rate_div` or hooking `tready` to the counter generator ensures lossless transfer.

---

## 8. Verification Results & Diagnostic Resolution

Following the soldering of the clock and data interconnects:

1. **Forwarded Clock Stability**:
   * Master 20 MHz forwarded clock from ESP32 GPIO 41 to MicroZed Pin `U18` locked immediately (`MMCM PLL Status: LOCKED`).
   * Software-triggered hardware reset (`wifisdr-ctl --esp-reset`) pulls ESP32 `EN` low via PL Pin `U13`, rebooting the ESP32 and re-locking within 1 second.
2. **Diagnostic Suite Verification (`wifisdr-diag`)**:
   * Software updated to parse physical 32-bit IQ sample pairs without synthetic mock headers and flush in-flight post-reset buffers.
   * **Results on Live Target**:
     * Monotonic Ramp Test: `[PASS]` (0 violations across 50 frames).
     * Complex CW Sinusoid Test: `[PASS]` (409,350 samples, RMS_I: 19395.6, RMS_Q: 19395.6).
     * PRBS Noise Pattern Test: `[PASS]` (50 frames).
     * Overall Health Status: **`[HEALTHY]`**.
3. **Live Radio Streaming & DMA Capture (`wifisdr-capture`)**:
   * Captured 25 and 50 frames of live streaming data over physical 16-bit parallel bus into PS DDR3 DRAM.
   * **Measured DMA Throughput**: **66.65 MB/s (17.47 MSPS)** with 0 sequence discontinuities.

