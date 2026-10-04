# ESP32-S3 Radio SDR Architecture & Internals

This document records the technical findings, reverse-engineered behaviors, and timing constraints discovered regarding using the ESP32-S3 as an 80 MSPS Software-Defined Radio (SDR) front-end.

---

## 1. Undocumented Baseband I/Q Dump Engine

The ESP32-S3 contains an undocumented hardware diagnostic/debug engine in its Wi-Fi/Bluetooth modem that can bypass standard MAC and baseband processing to dump raw ADC samples directly into internal SRAM.

* **Sample Format**: Signed 10-bit In-phase (I) and 10-bit Quadrature (Q) pairs.
* **Sample Rates**:
  * **80 MSPS**: Full baseband sampling rate (80 million complex IQ pairs/sec), providing ~80 MHz of instantaneous RF span.
  * **16 MSPS**: Decimated mode (16 million complex IQ pairs/sec).
* **Native Word Layout**:
  The dump engine writes each sample pair as a 32-bit word into SRAM:
  * Bits `[9:0]`: 10-bit signed I (two's complement)
  * Bits `[19:10]`: 10-bit signed Q (two's complement)
  * Bits `[31:20]`: Unused (padding)
* **Raw Inflow Throughput**:
  At 80 MSPS with 4 bytes per pair, raw data pours into SRAM at **320 MB/s**.
* **Undocumented Hardware Registers**:
  * `DUMP_CTRL_REG` (`0x60033D5C`): Bit 31 enables capture run (`DUMP_CTRL_RUN`), bits 0..15 set ring length (16,384 pairs). Bit 16 enables 16 MSPS mode (`0x00010000`).
  * `DUMP_WRITE_INDEX_REG` (`0x60033D60`): Read-only current write index within the active bank ring.
  * `DUMP_CONFIG_REG` (`0x60033D90`): Dump config (`0x000C2040` for IQ).
  * `DUMP_BANK_SELECT_REG` (`0x600C101C`): Bits 0..3 route the hardware dump engine to physical SRAM bank 0..3.
  * SRAM Base: `0x3FCB0000` (Bank 0), `0x3FCC0000` (Bank 1), `0x3FCD0000` (Bank 2), `0x3FCE0000` (Bank 3). Each bank is 64 KiB (16,384 words).


---

## 2. RF Front-End & Frequency Tuning

* **Frequency Band**: Native 2.4 GHz ISM band (channels 1–14).
* **Extended Tuning Range (1.84 GHz – 2.79 GHz)**:
  * The RF PLL uses an LC VCO with a 512-step switched capacitor bank.
  * Tuning involves writing the frequency divisor word, sweeping the 512 capacitor codes, and centering on the longest range where the PLL lock detector stays asserted.
  * By enabling an undocumented **5/6 LO conversion mode**, the lower frequency reach extends down to ~1.84 GHz (covering 13 cm amateur radio, DECT, and PCS bands).
* **Center Frequency**: Nominal LO at 2440 MHz gives an instantaneous RF span from 2400 MHz to 2480 MHz.
* **RF Sign Convention**: Raw ESP downconversion convention is `LO - RF` for `I + jQ`.

---

## 3. Four-Bank Rotating SRAM Buffer & Alternating Lane Ping-Pong

At 320 MB/s inflow, CPU cores cannot process samples in-place without collision. The acquisition architecture uses **four rotating 64 KiB SRAM buffers** (16,384 sample pairs per bank):

* **Bank 0 & Bank 2**: Serviced exclusively by **Core 0** (transmitted over **Lane 0** as Even sequence numbers).
* **Bank 1 & Bank 3**: Serviced exclusively by **Core 1** (transmitted over **Lane 1** as Odd sequence numbers).
* **Alternating Time-Slice (Ping-Pong)**:
  * When Bank 0 fills, the ADC dump engine switches to Bank 1.
  * Core 0 transmits Bank 0 on Lane 0 (~190 µs). Meanwhile, Bank 1 is filling up.
  * When Bank 1 fills, Core 1 transmits Bank 1 on Lane 1.
  * While Core 1 transmits on Lane 1, **Core 0 is idle** (~200 µs), giving it plenty of slack to service UART commands, poll status, and prepare Bank 2 without stalling.
  * This ping-pong cadence provides continuous gapless acquisition with **50% CPU duty cycle** per core.

---

## 4. Bare-Metal Transmit Kernel & `wur.gpio_out`

Standard memory-mapped GPIO access (`GPIO.out_w1ts`, `GPIO.out_w1tc`) takes multiple APB cycles and suffers bus arbitration jitter. To achieve the required output rate, the firmware runs bare-metal assembly loops on both Xtensa LX7 cores at 240 MHz:

* **Dedicated GPIO Instructions**:
  The Xtensa instruction `wur.gpio_out` (Write User Register: GPIO_OUT) writes a register directly to the CPU's dedicated GPIO output lines in a single processor cycle.
* **16-bit Parallel Bus (Two Alternating 8-bit Lanes)**:
  * **Core 0** drives 8 pins (Lane 0): GPIO `4, 5, 6, 7, 15, 16, 17, 18`
  * **Core 1** drives 8 pins (Lane 1): GPIO `3, 46, 9, 10, 11, 12, 13, 14`
* **SIMD Bit Packing (16 Pairs into 40 Bytes)**:
  * Unpacked 32-bit format (10-bit I, 10-bit Q) at 80 MSPS is 320 MB/s.
  * An optimized assembly routine uses Xtensa LX7 128-bit PIE (SIMD) vector instructions (`ee.vld.128`) and hardware zero-overhead loops (`wsr.lcount`) to pack 16 IQ pairs into 40 bytes (32 bytes low-order 16 bits + 8 bytes high nibbles).
  * Payload bandwidth is reduced to **200 MB/s**.
* **120 MHz Byte Rate & Cadence**:
  * 40 bytes are emitted in **91 CPU cycles** per lane ($2 \times 240\text{ MHz} \times 40 / 91 \approx 211\text{ MB/s}$).
  * Every byte is held for **2 CPU cycles** ($240\text{ MHz} / 2 = 120\text{ MHz}$).
  * The ~11 MB/s positive margin over the 200 MB/s payload absorbs markers, headers, trailers, and bank transitions.


---

## 5. Forwarded Hardware Clock (GPIO 41)

Because the ESP32 CPU is 100% busy in the transmit loop and bit-banging an additional clock pin would consume CPU cycles and induce jitter:
* The ESP32-S3's **I2S peripheral** is configured in master clock output mode to generate a continuous **20.000 MHz clock on GPIO 41**.
* This clock is locked to the ESP's main crystal oscillator.
* The receiving FPGA multiplies this 20 MHz reference clock via an internal MMCM/PLL to synchronize its 240 MHz sampler directly with the ESP's instruction execution timing.

---

## 6. SRAM Bank Contention & Memory Placement

During testing of this technique, random instruction/data stalls occurred when both cores accessed the same internal SRAM memory bank simultaneously. A single stall derails the cycle-accurate output loop and breaks FPGA link synchronization.

* **Mitigation**: A dedicated linker script (`memory.ld`) strictly maps:
  * Core 0 code and local stack into SRAM Bank 0 / 1 (`0x40380000`)
  * Core 1 code and local stack into SRAM Bank 2 / 3 (`0x40378000`)
  * Hardware sample dump buffers into dedicated, non-overlapping SRAM regions (`0x3FCB0000`–`0x3FCEFFFF`)

---

## 7. Hardware Register Configuration Details

### Dedicated GPIO Output Matrix Mapping
To route the Xtensa `wur.gpio_out` instruction directly to physical pins:
* **Core 0 (Lane 0)**:
  * Registers: `GPIO_FUNC0_OUT_SEL_CFG_REG + 4*pin` set to `PRO_ALONEGPIO_OUT[0..7]_IDX | GPIO_FUNC0_OEN_SEL`
  * Pins: GPIO 4, 5, 6, 7, 15, 16, 17, 18
* **Core 1 (Lane 1)**:
  * Registers: `GPIO_FUNC0_OUT_SEL_CFG_REG + 4*pin` set to `CORE1_GPIO_OUT[0..7]_IDX | GPIO_FUNC0_OEN_SEL`
  * Pins: GPIO 3, 46, 9, 10, 11, 12, 13, 14

### Hardware 20 MHz Forwarded Clock Generation
To produce a continuous, zero-jitter 20 MHz reference without CPU overhead:
* Peripheral: **I2S0**
* Clock Source: `BBPLL 240 MHz` (`I2S_CLK_SRC_PLL_240M`)
* Divider: `TX_CLKM_DIV_NUM = 12` ($240\text{ MHz} / 12 = 20.000\text{ MHz}$)
* Output Routing: Connect `I2S0_MCLK_OUT_IDX` via GPIO matrix to **GPIO 41**, enabled in `GPIO_ENABLE1_W1TS_REG` (bit 9).

---

## 8. Runtime Frequency Tuning & UART Control Protocol

When an SDR application (e.g., SDR++, GQRX, GNU Radio) tunes the frequency via `rtl_tcp`, the tuning parameter is propagated to the ESP32-S3 over a dedicated UART link:

```
  +──────────────────+   TCP Port 1234   +──────────────────────+
  | Client SDR App   | ────────────────► | rtl_tcp_server (PS)  |
  | (GQRX / SDR++)   |  cmd 0x01: Freq   +──────────┬───────────+
  +──────────────────+                              │ UART (/dev/ttyPS1)
                                                    ▼ "FREQ 2412000000\n"
                                         +──────────────────────+
                                         | ESP32-S3 Core 0      |
                                         | - poll_uart_commands |
                                         | - radio_set_frequency|
                                         +──────────────────────+
```

### 1. Serial Command Format
* **Baud Rate**: 115,200 baud (8N1) on ESP32-S3 UART0 (or auxiliary serial link).
* **Command Strings**:
  * `FREQ <hz>\n`: Tunes RF center frequency (e.g., `FREQ 2412000000` for Wi-Fi Channel 1).
  * `GAIN <0..31>\n`: Sets RF low-noise amplifier (LNA) and baseband programmable gain amplifier (PGA).

### 2. Frequency Synthesizer Algorithm (`radio_set_frequency`)
* **Frequency Range**: 2400.000 MHz to 2484.000 MHz.
* **LO Conversion Mode**:
  * **Normal Mode** ($\ge 2440\text{ MHz}$, Channels 7–14):
    $$f_{\text{target}} = f_{\text{RF}}$$
  * **5/6 LO Mode** ($< 2440\text{ MHz}$, Channels 1–6):
    The internal mixer uses a 5/6 prescaler to avoid spurious harmonics near baseband, requiring the RF PLL to run at:
    $$f_{\text{target}} = \frac{6}{5} \times f_{\text{RF}}$$
* **Fractional-N Sigma-Delta Modulator (SDM)**:
  From the 40 MHz reference crystal:
  $$\text{sdm\_val} = \left\lfloor\frac{f_{\text{target}} \times 2^{18}}{40\times 10^6}\right\rfloor$$
* **Capacitor Trim Calibration**:
  The on-chip LC VCO contains a 9-bit binary-weighted capacitor trim bank (codes $0 \dots 511$).
  Upon tuning, the firmware sweeps the capacitor codes to determine the upper and lower boundaries of the PLL lock window, and sets the operating code to the exact midpoint for maximum thermal stability.


