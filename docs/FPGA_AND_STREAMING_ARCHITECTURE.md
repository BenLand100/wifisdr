# FPGA Gateware & Data Streaming Architecture

This document records the architectural details of the FPGA Programmable Logic (PL) processing pipeline, Zynq PS-PL interconnect, memory subsystem, and host network streaming server.

---

## 1. PL Clocking Architecture

```
  ESP32-S3 Forwarded Clock
       [GPIO 41]
           │ 20.000 MHz
           ▼
    +─────────────+
    |   IBUFG     | (MRCC Input Pin)
    +─────────────+
           │
           ▼
    +─────────────+
    | MMCME2_ADV  | (Clocking Wizard Core)
    +─────────────+
           ├───────────────► 240.000 MHz (CLK_SAMPLE: Input Bit Sampler)
           ├───────────────► 120.000 MHz (CLK_CORE: Deserializer, Depacker, AXI-Stream)
           └───────────────►  50.000 MHz (CLK_AXI_LITE: Control / Status Registers)
```

* **Reference Input**: 20.000 MHz square wave from ESP32-S3 I2S master clock output.
* **MMCM Multiplier/Divider**:
  * VCO Frequency: 1200 MHz (`CLKFBOUT_MULT_F = 60.0`, `DIVCLK_DIVIDE = 1`)
  * `CLKOUT0` (240 MHz): `DIVIDE = 5` (Sampling clock)
  * `CLKOUT1` (120 MHz): `DIVIDE = 10` (Core processing and AXI-Stream clock)
* **Phase Adjustment**: A programmable phase shift in the MMCM allows tuning the exact sampling edge to land safely in the center of the ESP32 GPIO data eye.

---

## 2. Bus Deserializer & Depacker Pipeline

```
  16-bit GPIO [15:0] ──► [Input Delay / Reg] ──► [Marker Detector]
                                                        │
                                                        ▼
  AXI-Stream Master ◄── [CRC Check] ◄── [SIMD Depacker (40B -> 16 Pairs)]
  (32-bit: {Q, I})
```

1. **Input Sampling**:
   * The 16 GPIO pins are sampled on the 240 MHz clock.
   * Double-buffering / input flops in the IOB ensure clean metastability-free capture.
2. **Synchronization & Framing**:
   * The ESP32 firmware prefixes each transmission unit with a specific 32-bit sync marker.
   * The framer locks onto the marker to establish sample word alignment.
3. **Depacker (20-bit Packed -> 32-bit Complex IQ)**:
   * Reverses the ESP32 SIMD packing scheme: Every 40 bytes of incoming payload contains 16 sample pairs.
   * Extracts signed 10-bit I and signed 10-bit Q for each pair, sign-extending them to 16-bit two's complement integers.
   * Outputs 32-bit words formatted as `{Q[15:0], I[15:0]}` on an `axis_data` bus.
4. **Link Integrity Check**:
   * Computes CRC-32 over the incoming frame payload and compares it with the trailer CRC transmitted by the ESP32.
   * Tracks total received samples, valid frames, and dropped link units in AXI-Lite accessible status registers.

---

## 3. Zynq PS-PL Interconnect & DDR3 Ring Buffer

```
  +─────────────────────────────────────────────────────────────+
  |                   PL (Programmable Logic)                   |
  |                                                             |
  |  WiFiSDR Pipeline  ──►  AXI DMA (S2MM)                      |
  |  (AXI4-Stream)          (Scatter-Gather / Circular Ring)    |
  |                               │                             |
  +───────────────────────────────┼─────────────────────────────+
                                  │ AXI4 Master (64-bit @ 120 MHz)
                                  ▼
  +─────────────────────────────────────────────────────────────+
  |                   PS (Processing System)                    |
  |                                                             |
  |                        S_AXI_HP0 Port                       |
  |                               │                             |
  |                               ▼                             |
  |                        AXI Interconnect                     |
  |                               │                             |
  |                               ▼                             |
  |                  Multi-Port DDR Controller                  |
  |                               │                             |
  |                               ▼                             |
  |                     1 GB DDR3 SDRAM Memory                  |
  |                  (256 MiB Reserved CMA Block)               |
  +─────────────────────────────────────────────────────────────+
```

* **High-Performance Port (`S_AXI_HP0`)**:
  * 64-bit wide AXI slave port on the PS.
  * Running at 120 MHz, the theoretical bandwidth is $64 \times 120 \times 10^6 / 8 = 960\text{ MB/s}$, providing ample headroom for the ~200 MB/s raw payload.
* **Direct Memory Access (AXI DMA)**:
  * Operates in circular/cyclic buffer mode with a descriptor chain allocated in contiguous DRAM.
  * Writes sample packets continuously without CPU core intervention.

---

## 4. PS Linux OS & Host Network Streaming (`rtl_tcp`)

* **Kernel Buffer Access**:
  * A continuous memory block (e.g., 256 MiB) is reserved in the Linux device tree (`reserved-memory` node).
  * The user-space daemon accesses the buffer via UIO (`/dev/uio0`) or direct memory mapping (`/dev/mem`).
* **`rtl_tcp` Server Daemon**:
  * Listens on TCP port 1234.
  * Implements standard RTL-SDR protocol commands:
    * `0x01`: Set frequency (relayed to ESP32 over serial UART)
    * `0x02`: Set sample rate
    * `0x03`: Set gain mode
    * `0x04`: Set tuner gain
  * Streams raw IQ bytes over Gigabit Ethernet directly to client SDR software (SDR++, GQRX, GNU Radio).

---

## 5. Stretch Goal: PL Digital Down-Conversion (DDC)

For continuous real-time streaming without overflowing Gigabit Ethernet bandwidth:

```
  80 MSPS IQ Stream
        │
        ▼
  +───────────+
  | NCO Mixer | ◄── Frequency Offset (-40 MHz to +40 MHz via AXI-Lite)
  +───────────+
        │
        ▼
  +─────────────────+
  |  CIC Decimator  | ◄── Rate R (e.g., /8, /16, /32, /320)
  +─────────────────+
        │
        ▼
  +─────────────────+
  | Halfband / FIR  | ◄── Passband droop compensation & anti-aliasing
  +─────────────────+
        │
        ▼
  Decimated Stream (e.g., 10 MSPS, 2.5 MSPS, 250 ksps)
  ──► AXI DMA ──► Gigabit Ethernet (Continuous, 0 drops)
```
