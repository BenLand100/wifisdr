# ESP32-S3 Firmware Architecture & Build Guide

This document provides a comprehensive reference for the dual-core bare-metal firmware running on the ESP32-S3 SDR front-end, including memory partitioning, assembly timing, protocol framing, and build/flash instructions.

---

## 1. System Execution Overview

The firmware operates as a bare-metal, dual-core polling loop with **zero RTOS overhead, no dynamic heap allocation, and disabled interrupts**. This guarantees completely deterministic, jitter-free execution.

```
                  Power-On / Reset (ROM Bootloader)
                                 │
                                 ▼
                     Core 0 Entry (core0_start)
                                 │
      ┌──────────────────────────┴──────────────────────────┐
      ▼                                                     ▼
 [Core 0: Control & Lane 0]                            [Core 1: Lane 1]
  1. Configure Dedicated GPIOs (Lane 0 & Lane 1)        1. Wait for launch signal
  2. Start 20 MHz Clock Output on GPIO 41               2. Enter capture_core1_run()
  3. Power on RF modem & calibrate PLL                  3. Alternate Bank 1 & Bank 3
  4. Launch Core 1 (core1_start)                        4. Stream Lane 1 over GPIOs
  5. Enter capture_core0_run()
  6. Alternate Bank 0 & Bank 2
  7. Stream Lane 0 over GPIOs
```

---

## 2. Memory Architecture & Contention Mitigation (`memory.ld`)

### The SRAM Bank Stall Problem
The ESP32-S3 internal SRAM is physically organized into independent memory banks. If Core 0 and Core 1 attempt to access different addresses within the **same memory bank** on the same clock cycle, the internal crossbar switch inserts hardware wait states (pipeline stalls).
* In standard applications, this stall is negligible (< 10 ns).
* In cycle-exact GPIO streaming, **a single stalled cycle throws the receiving FPGA's sampling window out of phase**, corrupting the stream.

### Solution: Strict L1 SRAM Bank Isolation
The custom linker script [`esp32/memory.ld`](file:///home/benland100/Desktop/wifisdr/esp32/memory.ld) physically segregates all code, data, and capture buffers into distinct SRAM banks:

```
Address Range             Size     Target Bank       Owner / Usage
─────────────────────────────────────────────────────────────────────────────
0x40374000 - 0x40377FFF   16 KiB   SRAM0 (Bank 0)    Exception & Vector Table
0x40378000 - 0x4037FFFF   32 KiB   SRAM0 (Bank 1)    Core 1 Code (.core1_text, .tx_lane1)
0x40380000 - 0x4038FFFF   64 KiB   SRAM1 (Bank 2)    Core 0 Code (.core0_start, .text, .tx_lane0)
0x3FCA0000 - 0x3FCA1FFF    8 KiB   SRAM1 (Bank 3)    Global Initialized Data (.data)
0x3FCA2000 - 0x3FCACFFF   44 KiB   SRAM1 (Bank 3)    Work Area, Stack & BSS (.bss)
0x3FCB0000 - 0x3FCBFFFF   64 KiB   SRAM2 (Bank 4)    Capture Buffer 0 (Core 0 Lane 0)
0x3FCC0000 - 0x3FCCFFFF   64 KiB   SRAM2 (Bank 5)    Capture Buffer 1 (Core 1 Lane 1)
0x3FCD0000 - 0x3FCDFFFF   64 KiB   SRAM3 (Bank 6)    Capture Buffer 2 (Core 0 Lane 0)
0x3FCE0000 - 0x3FCEFFFF   64 KiB   SRAM3 (Bank 7)    Capture Buffer 3 (Core 1 Lane 1)
```

By ensuring that:
1. Core 0 fetches instructions only from `0x40380000`
2. Core 1 fetches instructions only from `0x40378000`
3. Core 0 accesses only Banks 0 and 2 (`0x3FCB0000` and `0x3FCD0000`)
4. Core 1 accesses only Banks 1 and 3 (`0x3FCC0000` and `0x3FCE0000`)
Both cores run at maximum speed (240 MHz) with **zero bus arbitration stalls**.

---

## 3. Link Frame Format & Timing on Wire

Each transmission unit corresponds to one complete 64 KiB SRAM buffer (16,384 complex IQ pairs). The wire format on each 8-bit lane follows a strict sequence:

```
+-------------------------------------------------------------------------------+
| Lead Sync Marker | Header (8B) | Payload (1024 x 40B Groups) | Trailer (8B)   |
| 240 cyc 0xFF     | SeqID (4B)  | 16 IQ Pairs Packed to 40B   | Checksum (4B)  |
| 1 cyc 0x00       | Layout (4B) | Total: 40,960 Bytes         | EndMark (4B)   |
+-------------------------------------------------------------------------------+
```

### Detailed Field Breakdown

1. **Lead Sync Marker**:
   * Line driven to `0xFF` for 240 CPU cycles ($1.0\,\mu\text{s}$ at 240 MHz).
   * Followed by a single transition to `0x00`.
   * The falling edge signals the FPGA deserializer to arm the frame reception pipeline.
2. **8-Byte Header**:
   * `Sequence ID` (32-bit Little-Endian): Monotonically increasing unit counter.
   * `Layout Word` (32-bit Little-Endian):
     * Bits `[13:0]`: First sample index in ring (`0`)
     * Bits `[27:14]`: Number of samples (`16,384`)
     * Bits `[29:28]`: Bank index (`0, 1, 2, or 3`)
     * Bits `[31:30]`: Link version (`1`)
3. **Payload Groups (16 Pairs into 40 Bytes)**:
   * 1,024 groups per frame = 16,384 sample pairs.
   * Raw ADC stores each pair as 32 bits: `I[9:0]` in bits `[9:0]`, `Q[9:0]` in bits `[19:10]`.
   * Packed structure:
     * **Bytes 0..31**: Low 16 bits of each pair ($\{Q[5:0], I[9:0]\}$).
     * **Bytes 32..39**: Upper 4 bits of pairs $(2k, 2k+1)$ packed into byte $k$:
       * Low nibble: $Q[9:6]$ of pair $2k$
       * High nibble: $Q[9:6]$ of pair $2k+1$
   * Reduces throughput from 320 MB/s to 200 MB/s.
4. **8-Byte Trailer**:
   * `Checksum` (32-bit Little-Endian): Running XOR accumulator across all sample words.
   * `End Marker` (32-bit Little-Endian): Fixed constant `0x55AA55AA`.

---

## 4. Cycle-Exact Assembly Kernel (`transmit.S`)

The core output loop in [`esp32/src/transmit.S`](file:///home/benland100/Desktop/wifisdr/esp32/src/transmit.S) uses the Xtensa `wur.gpio_out` instruction:

```assembly
/* Write four bytes of register \reg, least significant first */
.macro SEND_WORD reg
    wur.gpio_out \reg      /* Output Byte 0 */
    srli \reg, \reg, 8
    wur.gpio_out \reg      /* Output Byte 1 */
    srli \reg, \reg, 8
    wur.gpio_out \reg      /* Output Byte 2 */
    srli \reg, \reg, 8
    wur.gpio_out \reg      /* Output Byte 3 */
.endm
```

* **Timing**: At 240 MHz, each instruction takes 1 cycle (4.167 ns). Each byte is placed on the bus in 2 cycles (8.333 ns), producing an effective byte rate of **120 MB/s per lane** (240 MB/s aggregate).
* **Interleaving**: Checksum accumulation (`xor a10, a10, a7`) and buffer pointer increments (`addi a3, a3, 4`) are interleaved between byte shifts to ensure uniform instruction timing.

---

## 5. Hardware Clock Output on GPIO 41 (`clock_out.c`)

The forwarded clock is generated completely in hardware via the **I2S0 MCLK generator**:
* Clock Source: 240 MHz BBPLL (`I2S_CLK_SRC_PLL_240M`)
* Divider: 12
* Resulting Frequency:
  $$\frac{240\text{ MHz}}{12} = 20.000\text{ MHz}$$
* Register Configuration:
  * `I2S_TX_CLK_CONF_REG(0)`: `TX_CLK_SEL = 2`, `TX_CLKM_DIV_NUM = 12`, `TX_CLK_EN = 1`
  * `GPIO_FUNC0_OUT_SEL_CFG_REG + 4*41`: Routed to signal `I2S0_MCLK_OUT_IDX`
  * `GPIO_ENABLE1_W1TS_REG`: Bit 9 asserted (GPIO 41 output enable)

---

## 6. Building and Flashing

### Prerequisites
1. **Xtensa Toolchain**: `xtensa-esp32s3-elf-gcc` (from ESP-IDF v5.x).
2. **Flash Tool**: `esptool.py` (Python package).

### Building with Standalone Makefile
```bash
cd esp32
# Ensure toolchain is in your PATH
export PATH=$HOME/.espressif/tools/xtensa-esp32s3-elf/esp-13.2.0_20230928/xtensa-esp32s3-elf/bin:$PATH

# Build ELF and binary
make
```

Output files:
* `build/wifisdr_esp32.elf`: Linked executable with map and debug symbols
* `build/wifisdr_esp32.bin`: Raw binary ready for flashing
* `build/wifisdr_esp32.asm`: Disassembly listing for cycle timing verification

### Flashing to ESP32-S3
Connect the ESP32-S3 via its USB-UART COM port:
```bash
make flash ESPTOOL_PORT=/dev/ttyUSB0
```
Or manually with `esptool.py`:
```bash
esptool.py --chip esp32s3 --port /dev/ttyUSB0 --baud 921600 write_flash 0x0 build/wifisdr_esp32.bin
```
