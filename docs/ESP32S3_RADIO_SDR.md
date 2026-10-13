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

## 3. Two-Bank Rotating SRAM Buffer & Alternating Lane Ping-Pong

At 320 MB/s inflow, CPU cores cannot process samples in-place without collision. The acquisition architecture uses **two alternating 64 KiB SRAM buffers** (16,384 sample pairs per bank):

* **Bank 0 (`0x3FCB0000`)**: Serviced exclusively by **Core 0** (transmitted over **Lane 0** as Even sequence numbers).
* **Bank 1 (`0x3FCC0000`)**: Serviced exclusively by **Core 1** (transmitted over **Lane 1** as Odd sequence numbers).
* **Alternating Time-Slice (Ping-Pong)**:
  * When Bank 0 fills (15,360 samples = 192 µs), the ADC dump engine switches to Bank 1 via `DUMP_BANK_SELECT_REG`.
  * Core 0 transmits Bank 0 on Lane 0 (~364 µs). Meanwhile, Bank 1 is filling up.
  * When Bank 1 fills (192 µs later), Core 1 switches the ADC dump engine back to Bank 0 and transmits Bank 1 on Lane 1.
  * While Core 1 transmits on Lane 1, **Core 0 has finished transmitting Unit 0** (364 µs < 384 µs), giving it idle slack time to service UART commands, poll status, and prepare for the next unit without stalling.
  * **Inter-Lane Rendezvous (`lane_auth`)**: Sequence order is strictly enforced via shared atomic sequence authorization (`s_ring.lane_auth[lane]`), ensuring synchronized, gapless transmission.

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

During testing, memory corruption and bus stalls occurred when both cores or peripherals accessed conflicting internal SRAM memory banks.

* **Root Cause**:
  * In the ESP32-S3 memory architecture, SRAM Bank 2 (`0x3FCD0000`) and Bank 3 (`0x3FCE0000`) overlap with the FreeRTOS heap, Task Control Blocks (TCBs), and ESP-IDF ROM data (`0x3FCED710`).
  * Routing the hardware dump engine to Banks 2 and 3 obliterated FreeRTOS memory, triggering CPU resets (`rst:0xc (RTC_SW_CPU_RST)`).
* **Mitigation & Invariants**:
  * **2-Bank Isolation**: The acquisition engine routes only between physical Bank 0 (`0x3FCB0000`) and Bank 1 (`0x3FCC0000`). Banks 2 and 3 are never selected by `DUMP_BANK_SELECT_REG`.
  * **Dynamic Heap Reservation**: `SOC_RESERVE_MEMORY_REGION(0x3FCB0000, 0x3FCD0000, capture_sram)` excludes the 128 KiB capture area from the ESP-IDF heap allocator.
  * **Per-Core Bank Assignment**: Core 0 reads strictly from Bank 0, while Core 1 reads strictly from Bank 1.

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
* **Baud Rate**: 115,200 baud (8N1) on ESP32-S3 UART0 and native USB-Serial-JTAG (`/dev/ttyACM0`).
* **Command Strings**:
  * `FREQ <hz>\n`: Tunes RF center frequency (e.g., `FREQ 2412000000` for Wi-Fi Channel 1). Range: 1,841,666,667 Hz to 2,790,000,000 Hz.
  * `GAIN <0..63>\n`: Sets RF low-noise amplifier (LNA) and baseband programmable gain amplifier (PGA).
  * `STATUS\n`: Returns streaming state, frequency, normal vs 5/6 mode, PLL lock flag, median capacitor code, lock window boundaries, and gain stages.

### 2. Frequency Synthesizer Algorithm (`radio_set_frequency`)
* **Frequency Range**: 1,841.67 MHz to 2,790.00 MHz.
* **LO Conversion Mode**:
  * **Normal Mode** ($\ge 2210\text{ MHz}$):
    $$\text{step\_hz} = 30,000,000\text{ Hz}$$
    $$\text{CKGEN Block } 0x65 \text{ Register } 0 \text{ Bit } 4 = 0$$
  * **5/6 LO Mode** ($< 2210\text{ MHz}$):
    $$\text{step\_hz} = 25,000,000\text{ Hz}$$
    $$\text{CKGEN Block } 0x65 \text{ Register } 0 \text{ Bit } 4 = 1 \text{ (Bit mask } 0x10\text{)}$$
* **Fractional-N Sigma-Delta Modulator (SDM)**:
  From the 40 MHz reference crystal and 24-bit SDM word:
  $$\text{scaled} = \left\lfloor\frac{f_{\text{target}} \times 65536 + \text{step\_hz}/2}{\text{step\_hz}}\right\rfloor$$
  $$\text{sdm\_val} = \text{scaled} - (32 \times 65536)$$
  $$\text{pll\_hz} = \left\lfloor\frac{30,000,000 \times \text{scaled} + 32768}{65536}\right\rfloor$$
  $$\text{effective\_lo\_hz} = \left\lfloor\frac{\text{step\_hz} \times \text{scaled} + 32768}{65536}\right\rfloor$$
  The SDM word is written to I2C Block `0x63`:
  - `reg 0 = 0x07`
  - `reg 3 = (sdm_val >> 16) & 0xFF`
  - `reg 4 = (sdm_val >> 8) & 0xFF`
  - `reg 5 = sdm_val & 0xFF`
  - `reg 0 = 0x17`
* **PLL Calibration Sequence**:
  1. Set software ownership in `RFPLL_OWNER_REG` (`0x6000E0C4`, bit 25).
  2. Toggle PLL calibration in `I2C_RFPLL` (`0x62`) reg 0: bits `0x40`, `0x20` sequence.
  3. Poll `I2C_RFPLL` reg 7 bit 1 until calibrated (max 100 polls of 20 µs).
* **Capacitor Trim Calibration (Real Sweep)**:
  The on-chip LC VCO contains a 9-bit binary-weighted capacitor trim bank (codes $0 \dots 511$).
  Upon tuning, the firmware sweeps all 512 capacitor codes using `I2C_RFPLL` reg 1 (`cap[7:0]`) and reg 2 bit 4 (`cap[8]`).
  At each code (20 µs dwell), it checks lock detector `(I2C_RFPLL reg 12 >> 2) & 3 == 0`.
  The firmware finds the longest contiguous interval of locked codes and sets the operational code to the median:
  $$\text{cap\_code} = \text{best\_start} + \left\lfloor\frac{\text{best\_length} - 1}{2}\right\rfloor$$
* **Empirical Silicon Lock Windows (Measured on Target)**:
  | Frequency | Mode | Median Cap | Lock Window | Window Width |
  |---|---|---|---|---|
  | 1850 MHz | 5/6 | 368 | 363 .. 373 | 11 codes |
  | 1900 MHz | 5/6 | 314 | 310 .. 319 | 10 codes |
  | 2000 MHz | 5/6 | 220 | 215 .. 225 | 11 codes |
  | 2412 MHz | Normal | 211 | 206 .. 216 | 11 codes |
  | 2440 MHz | Normal | 191 | 187 .. 196 | 10 codes |
  | 2484 MHz | Normal | 162 | 157 .. 167 | 11 codes |
  | 2600 MHz | Normal | 90 | 86 .. 95 | 10 codes |
  | 2700 MHz | Normal | 36 | 31 .. 41 | 11 codes |

### 3. Analog Front-End Gain Control (`radio_set_gain`)
* **AGC Forcing**:
  - `AGC_CTRL_REG` (`0x6001C01C`): bits 16..22 set to `0x7F`.
  - `AGC_DISABLE_REG` (`0x6001C034`): bit 7 set to `1` (disables Wi-Fi hardware AGC).
  - `AGC_RX_FORCE_REG` (`0x6001C080`): bit 0 set to `1` (forces receive mode).
  - `AGC_GAIN_FORCE_REG` (`0x6001C02C`): bits 24..30 set to gain index (0..63), bit 23 forced.
* **PBUS Direct Stage Configuration**:
  - `PBUS_CTRL_REG` (`0x60006104`): bit 0 set to 1 (takes CPU ownership of PBUS).
  - `pbus_write(1, 2, rf_gain)` writes physical RF LNA stage.
  - `pbus_write(0, 1, bb_gain)` writes physical Baseband VGA stage.

### 4. Out-of-Band Retune Coordination During Active 80 MSPS Streaming
* When a `FREQ` command arrives while streaming:
  1. If in `CAPTURE_MODE_LIVE_RADIO`, the DMA dump engine is momentarily stopped (`DUMP_CTRL_REG &= ~DUMP_CTRL_RUN`).
  2. RF PLL reprogramming, SDM update, and 512-code capacitor sweep execute on Core 0 (~10 ms).
  3. If in `CAPTURE_MODE_LIVE_RADIO`, the DMA dump engine is restarted.
  4. Pacing cycle reference `target_cycle` is immediately resynchronized:
     $$\text{target\_cycle} = \text{cpu\_cycles}()$$
     This prevents Core 0 from bursting queued frames to catch up after the 10 ms calibration pause, maintaining smooth, continuous 80 MSPS transmission without FIFO overflow or link dropouts.

### 5. High-Rate Retune Debouncing (`rtl_tcp_server`)
When a user scrolls the mouse wheel across the waterfall or frequency bar in SDR applications (such as SDR++), dozens of `0x01` frequency change commands can be issued in a fraction of a second.
* **Problem**: The ESP32 512-step capacitor sweep takes ~10–15 ms per retune. Bombarding UART with back-to-back `FREQ` commands causes UART RX FIFO overflows and prevents PLL lock.
* **Solution**: A dedicated background worker thread (`esp32_tuner_worker`) in `rtl_tcp_server` buffers the requested frequency under a mutex condition variable and implements a **50 ms debounce delay window**.
* Intermediate scroll ticks coalesce seamlessly into the latest target frequency, ensuring the physical ESP32 RF PLL is tuned only once scrolling pauses, preserving link stability and responsive waterfall interactivity.

---

## 5. MicroZed Hardware Control Link (UART0 over EMIO)

Rather than controlling the ESP32 front-end from host serial connections (which is strictly forbidden in normal SDR operation), the Zynq Processing System (PS) on the MicroZed controls the ESP32 directly across the physical carrier headers:

* **Zynq Architecture**:
  * Zynq PS `UART0` peripheral enabled and routed through **EMIO** to PL fabric.
  * PL pin `U14` (`IO_L2P_T0_34` on MBCC-BK0 Header J5.21) drives **`uart0_tx`** (MicroZed $\rightarrow$ ESP32 GPIO 44 RX).
  * PL pin `U15` (`IO_L2N_T0_34` on MBCC-BK0 Header J5.22) receives **`uart0_rx`** (ESP32 GPIO 43 TX $\rightarrow$ MicroZed).
* **Linux Kernel Device**:
  * Activated as `&uart0 { status = "okay"; current-speed = <115200>; };` in device tree.
  * Exposed on Linux as **`/dev/ttyPS1`** (xuartps driver at `0xE0000000`, IRQ 26).
* **ESP32 Firmware Configuration**:
  * Hardware UART0 configured at boot via ESP-IDF `uart_param_config` and `uart_set_pin(UART_NUM_0, 43, 44, ...)`.
  * Runs at 115200 baud, 8 data bits, no parity, 1 stop bit (8N1).
  * Polled non-blocking via hardware FIFO in both idle standby and live 80 MSPS SIMD streaming modes.
* **MicroZed Control Tooling**:
  * `wifisdr-ctl --esp-ping`: verifies bidirectional ping/pong.
  * `wifisdr-ctl --esp-status`: queries PLL frequency, lock state, capacitor code, and analog gain.
  * `wifisdr-ctl --esp-freq <Hz>`: retunes carrier LO (e.g. `2412000000` to `2462000000`).
  * `wifisdr-ctl --esp-gain <0..63>`: adjusts RF/BB analog gain.
  * `wifisdr-ctl --esp-start` / `--esp-stop`: starts/stops IQ sample streaming.
* **Network RTL-TCP Daemon Integration**:
  * `rtl_tcp_server` opens `/dev/ttyPS1` on MicroZed, translating incoming client tuning requests (`0x01` frequency tune, `0x04` gain adjustment, connection lifecycle `START`/`STOP`) straight to the ESP32 over `/dev/ttyPS1`.
  * Remote SDR software (e.g. SDR++, GQRX) connects solely over Ethernet TCP (`192.168.1.215:1234`), requiring zero serial connections on the host machine.
* **On-Boot Automated Initialization**:
  * Managed by `/etc/init.d/S90wifisdr` on the MicroZed rootfs.
  * Checks ESP32 responsiveness with `wifisdr-ctl --esp-ping`, pulsing hardware reset line `U13` if unresponsive.
  * Initializes the ESP32 into continuous 80 MSPS streaming (`wifisdr-ctl --esp-start`) prior to launching `rtl_tcp_server`.
  * The ESP32 remains in its streaming state continuously, so client disconnects and reconnects from SoapySDR, SDR++, or GQRX do not cause link restarts or PLL disruptions.


