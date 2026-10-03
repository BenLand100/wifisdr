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
    |   IBUFG     | (Pin U18, IO_L12P_T1_MRCC_34)
    +─────────────+
           │
           ▼
    +─────────────+
    | MMCME2_ADV  | (Custom MMCM Primitive Core)
    +─────────────+
           ├───────────────► 240.000 MHz (CLK_240M: Input Pin Sampler & CDC FIFO Write)
           ├───────────────► 120.000 MHz (CLK_120M: Depacker, Test Pattern & AXI4-Stream Master)
           └───────────────►  50.000 MHz (CLK_50M: AXI-Lite & Peripheral Control)
```

* **Reference Input**: 20.000 MHz clock from ESP32-S3 GPIO 41 connected to MRCC pin `U18` on Bank 34.
* **MMCM Frequency Synthesis**:
  * VCO Frequency: 1200.000 MHz (`CLKFBOUT_MULT_F = 60.0`, `DIVCLK_DIVIDE = 1`).
  * `CLKOUT0` (240.000 MHz): `DIVIDE = 5.0` (Bus sampling clock).
  * `CLKOUT1` (120.000 MHz): `DIVIDE = 10` (Core processing and AXI4-Stream clock).
  * `CLKOUT2` (50.000 MHz): `DIVIDE = 24` (Auxiliary / AXI-Lite clock).
* **Reset Synchronizer**: An active-high asynchronous reset synchronizer holds the 120 MHz pipeline in reset until the MMCM is locked (`LOCKED == 1`).

---

## 2. Bus Deserializer & CDC FIFO Subsystem

```
  Lane 0 GPIO [7:0] ──► [Double Flop 240M] ──► [Marker Detector] ──► [9-bit CDC FIFO] ──► Lane 0 Byte (120M)
                                                      │                     ▲
                                                      ▼                     │
                                               [Sync Token Gen] ────────────┘
```

1. **Input Double Synchronizer**:
   * Physical GPIO lines for Lane 0 (Core 0) and Lane 1 (Core 1) are registered through 2-stage synchronizers (`(* ASYNC_REG = "TRUE" *)`) in the 240 MHz clock domain.
2. **Marker Detector & Alignment Engine**:
   * Monitors for the lead sync marker: continuous `0xFF` held for >50 cycles (ESP32 transmits 240 cycles = 1.0 µs).
   * Detects the falling edge to the `0x00` delimiter.
   * Emits a 9-bit synchronization token `{1'b1, 8'h00}` into the FIFO.
   * Establishes the exact 2-cycle sample phase: samples on the stable center of the 2-cycle byte window (`phase == 1'b1`).
   * Protects against payload data mimicking markers by requiring at least 50 consecutive `0xFF` cycles.
3. **Asynchronous CDC FIFO (`wifisdr_cdc_fifo`)**:
   * Uses an 8-entry Gray-coded pointer dual-clock FIFO to transfer bytes from the 240 MHz sampling domain into the 120 MHz core processing domain.
   * Completely eliminates clock skew, phase misalignment, and sampling jitter between 240 MHz and 120 MHz.
   * Transmits `{sync_flag, data_byte[7:0]}`: on reading, `sync_flag == 1` asserts `lane_sync` to re-align the depacker state machine, and data bytes assert `lane_valid == 1`.

---

## 3. Sample Depacker & Integrity Verification Engine

```
  Lane 0 Stream ──► [Sync Reset] ──► [Header Parser] ──► [SIMD Depacker] ──► [Trailer & CRC Check]
                                                              │
                                                              ▼
                                                   AXI4-Stream Master
                                                    {Q[15:0], I[15:0]}
```

1. **Frame State Machine**:
   * `ST_WAIT_SYNC`: Awaits `lane0_sync` pulse from deserializer.
   * `ST_HEADER`: Ingests 8 bytes (4 bytes Sequence ID + 4 bytes Layout Word). Latches `current_seq`.
   * `ST_PAYLOAD`: Accumulates 1024 groups of 40 bytes (40,960 bytes total per transmission unit).
     * Bytes 0..31: Lower 16-bit packed data for 16 IQ sample pairs.
     * Bytes 32..39: Upper 4-bit nibbles for the 16 IQ pairs.
     * Each pair is extracted as signed 10-bit I and 10-bit Q, then sign-extended into 16-bit two's complement.
     * Running 32-bit CRC is accumulated over every received word.
   * `ST_TRAILER`: Ingests 8 bytes (4 bytes transmitted CRC + 4 bytes End Marker `0x55AA55AA`).
     * Compares calculated CRC with transmitted CRC.
     * Sets `stat_crc_mismatch = 0` on match, or `1` on error.
     * Increments `stat_frame_count`.
     * Asserts `sample_last` (`m_axis_tlast`) on the final sample of the unit.

---

## 4. Synthetic On-Demand Test Pattern Generator

For hardware validation and host software debugging without requiring physical ESP32-S3 radio transmissions:

```
  +─────────────────────────────────────────────────────────────+
  |               wifisdr_test_pattern Generator                |
  |                                                             |
  |  Mode 00: Monotonic Ramp Counter (I count up, Q count down) |
  |  Mode 01: Complex DDS CW Tone (64-entry Sine/Cosine LUT)    |
  |  Mode 10: Galois LFSR Wideband PRBS Pseudo-Random Noise     |
  |                                                             |
  |  Controls: enable, mode[1:0], rate_div[7:0]                 |
  +─────────────────────────────────────────────────────────────+
```

* **Mode 0 (`2'b00`) - Monotonic Counter Ramp**:
  * Emits sequential 16-bit integer ramp (I increments by 1, Q decrements by 1).
  * Ideal for bit-accurate DMA transfer testing, detecting dropped samples or buffer skips in Linux user space.
* **Mode 1 (`2'b01`) - Complex CW Sine/Cosine Tone**:
  * 64-point DDS lookup table initialized with 16-bit quarter-wave sinusoids ($A = \pm 24000$).
  * Emits a clean analytic carrier tone ($I = \cos(\theta), Q = \sin(\theta)$) to immediately verify FFT spectra, waterfall displays, and SNR in SDR++ or GQRX.
* **Mode 2 (`2'b10`) - PRBS Noise**:
  * 16-bit pseudo-random binary sequence generated via dual Galois LFSR polynomial taps.
  * Verifies wideband noise floor and filter responses.
* **Rate Divider (`rate_div[7:0]`)**:
  * Allows pacing sample output rate from full 120 MSPS down to lower test rates.
* **Source Mux**:
  * An internal multiplexer in `wifisdr_axis_top` routes either live radio samples or test pattern samples to the AXI4-Stream output.

---

## 5. Top-Level AXI4-Stream Master (`wifisdr_axis_top`)

* **Clock & Reset**:
  * `m_axis_aclk`: 120.000 MHz.
  * `m_axis_aresetn`: Synchronous active-low reset tied to MMCM lock.
* **Stream Signals**:
  * `m_axis_tdata[31:0]`: Standard 32-bit complex IQ sample format `{Q[15:0], I[15:0]}`.
  * `m_axis_tkeep[3:0]`: `4'b1111` (all 4 bytes valid).
  * `m_axis_tvalid`: Asserted when a sample word is valid.
  * `m_axis_tready`: Backpressure input from AXI DMA S2MM interface.
  * `m_axis_tlast`: Asserted at packet boundaries (every 16,384 samples).
* **Resource Utilization (Zynq xc7z010clg400-1)**:
  * Total Cells: 1,516
  * Slice LUTs: 552 (~3.1% of Zynq-7010 logic)
  * Slice Registers: 870 (~2.5% of Zynq-7010 flip-flops)
  * MMCM: 1 (MMCME2_ADV)
  * Global Buffers: 4 BUFG

---

## 6. Zynq PS-PL Interconnect & DDR3 Ring Buffer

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
