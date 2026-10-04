# FPGA Gateware & Data Streaming Architecture

This document records the architectural details of the FPGA Programmable Logic (PL) processing pipeline, Zynq PS-PL interconnect, memory subsystem, and host network streaming server.

---

## 1. PL Clocking Architecture

```
  ESP32-S3 Forwarded Clock (GPIO 41, 20 MHz) ─► IBUFG (U18, MRCC) ─► MMCME2_ADV (VCO 1200 MHz)
      ├─► 240.000 MHz  CLK_240M : pin sampler / input timing
      ├─► 120.000 MHz  CLK_120M : lane decoders (link_lane), unpackers (link_unpack), reorder
      └─►  50.000 MHz  CLK_50M  : auxiliary / control

  Zynq PS FCLK_CLK0 (100 MHz) : AXI-Lite, AXI DMA (SG + S2MM), SmartConnect, HP0
```

* **Reference Input**: 20.000 MHz from ESP32-S3 GPIO 41 on MRCC pin `U18` (Bank 34).
* **MMCM**: `CLKFBOUT_MULT_F = 60`, `CLKOUT0 = /5 = 240 MHz`, `CLKOUT1 = /10 = 120 MHz`, `CLKOUT2 = /24 = 50 MHz`.
* **Reset**: Synchronous active-low reset tied to MMCM `LOCKED`.
* **Asynchronous CDC Boundary**:
  The entire acquisition pipeline runs on the recovered 120 MHz ESP32-locked clock. Crossing into the PS 100 MHz domain is handled by a standard Xilinx `axis_data_fifo` (IS_ACLK_ASYNC=1, depth 4096 x 32 b) instance `axis_cdc` before the AXI DMA S2MM engine.

---

## 2. eSpDR Link Protocol & Reorder Pipeline

### Alternating Lane Cadence (Ping-Pong)
The ESP32 transmits units alternating between Lane 0 and Lane 1:
* **Lane 0 (Core 0)**: Units with Even sequence numbers (from Banks 0 and 2).
* **Lane 1 (Core 1)**: Units with Odd sequence numbers (from Banks 1 and 3).
* Each unit on the wire consists of:
  * **Marker**: `0xFF` held for 240 cycles (1 µs), then `0x00`.
  * **Header**: 8 bytes (32-bit sequence word, 32-bit layout word).
  * **Payload**: 40-byte groups (each group carries 16 IQ pairs; 32 bytes low 16 bits + 8 bytes high nibbles). Emitted in 91 cycles per group (120 MHz byte rate).
  * **Trailer**: 8 bytes (32-bit running checksum, 32-bit end marker `0xA5FAA96D`).

### FPGA Pipeline Stages
1. **`link_lane` (x2)**:
   * Detects the marker's falling edge to lock frame alignment.
   * Tracks the fixed 91-cycle kernel schedule, sampling each byte in the center of its 2-cycle hold time.
   * Validates header structure (version, unit length, sequence parity matching lane).
   * Verifies the 32-bit additive checksum and end marker.
2. **`link_unpack` (x2)**:
   * Collects 40-byte groups and reconstructs 16 individual 20-bit `{Q[9:0], I[9:0]}` sample pairs.
   * Drops padding pairs in partial head/tail groups according to layout word.
3. **`reorder`**:
   * Contains dual unit FIFOs for Lane 0 and Lane 1.
   * Reads sequence words and outputs units strictly in chronological sequence (0, 1, 2, 3...).
   * If a unit was dropped or corrupt, marks the exact sample gap.
4. **`wifisdr_axis_top`**:
   * Sign-extends 10-bit I and Q to 16-bit `{Q[15:0], I[15:0]}` (32-bit word).
   * Generates standard AXI4-Stream (`tdata`, `tvalid`, `tready`, `tlast`).


### Sample Depacker
`wifisdr_depacker` sign-extends the 8-bit I/Q to 16 bit, counts 16,384 samples/frame, asserts `tlast` on the
last sample, and maintains `frame_count` / `current_seq`. A new frame start while one is active (truncated frame)
also sets the sticky error bit (known limitation: that truncated packet gets no TLAST).

### Backpressure (`wifisdr_axis_out`)
The ESP32 cannot be stalled, so on `m_axis_tready` low the PL drops data instead of violating AXI-Stream rules
(`tdata/tlast` stable while `tvalid && !tready`). On overflow the rest of the frame is discarded and one zero-data
beat with `TLAST` is emitted as soon as the output register frees, so DMA descriptors always receive a terminated
(short) packet and later frames remain aligned. If *no* beat of a frame was forwarded, nothing is emitted for it.
Overflow sets the sticky `stat_crc_mismatch` bit. (Drop counter exists in RTL, not yet mapped to a register.)

### Verification (`scripts/run_sim.sh`, Vivado XSim with real MMCME2 model)
Self-checking testbench `fpga/tb/tb_wifisdr_pipeline.v` builds frames exactly like `transmit.S` (3 cycles/sample,
preamble/trailer) with payload bytes that equal the preamble values, and checks every sample + TLAST:
test pattern modes; live frames with lane-1 skews 0/+5/-7/+20/+1/-2 cycles (0 mismatches, `frame_count` = 6,
no error flag); lane-1 preamble lost then recovery; mid-frame `tready` stall (3990 beats then TLAST, error flagged)
then clean recovery frame; AXI-Stream stability monitor on all outputs.

---

---

## 3. Direct Sample Depacker & Integrity Verification Engine (Option A)

```
  16-bit Stream ──► [Sync Reset] ──► [Direct 8-to-16 Sign Extension] ──► AXI4-Stream Master
                                             │                         {Q[15:0], I[15:0]}
                                             ▼
                                     [Sample Counter 0..16383] ──► [TLAST on 16383]
```

1. **Stream Architecture**:
   * **Direct 1:1 Mapping**: Every word popped from the FIFO is immediately `{Q[7:0], I[7:0]}`.
   * Eliminates 40-byte group buffers, bit slicing, and 8-byte padding windows.
   * Sign-extends 8-bit two's complement into 16-bit:
     $$I_{\text{out}}[15:0] = \{\{8\{I[7]\}\}, I[7:0]\}$$
     $$Q_{\text{out}}[15:0] = \{\{8\{Q[7]\}\}, Q[7:0]\}$$
   * **Exact 64 KiB Packet Boundaries**: `sample_last` (`m_axis_tlast`) asserts synchronously on the 16,384th sample (`sample_cnt == 16383`), matching the AXI DMA S2MM descriptor length perfectly.
2. **Physical Pin Inspection Register (`0x43C00010`)**:
   * Register `REG_RAW_PINS` provides live voltage readings of all 16 physical pins (`{Lane 1[7:0], Lane 0[7:0]}`) mapped directly into PS memory space for zero-overhead continuity and short-circuit verification via `wifisdr-ctl --pins`.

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
  +─────────────────────────────────────────────────────────────────────────────+
  |                           PL (Programmable Logic)                           |
  |                                                                             |
  |  ESP32 GPIOs ──► [wifisdr_ip_top] ──── M_AXIS (32-bit @ 120 MHz)            |
  |                        ▲                      │                             |
  |                        │ S_AXI_LITE           ▼                             |
  |                        │               [axi_dma (S2MM SG)]                  |
  |                        │                      │                             |
  |                 [smc_gp (100M)]         M_AXI_S2MM (64-bit @ 120 MHz)       |
  |                        ▲                      │                             |
  |                        │                      ▼                             |
  |                        │               [smc_hp (Async Multi-Clock)]         |
  |                        │                      │                             |
  +────────────────────────┼──────────────────────┼─────────────────────────────+
                           │                      │ M00_AXI (64-bit @ 100 MHz)
                           ▼                      ▼
  +─────────────────────────────────────────────────────────────────────────────+
  |                           PS (Processing System 7)                          |
  |                                                                             |
  |       M_AXI_GP0 (100 MHz) ──────────┐    S_AXI_HP0 (64-bit @ 100 MHz)       |
  |                                     │                 │                     |
  |                                     ▼                 ▼                     |
  |                            [AXI Interconnect]   [DDR3 Controller]           |
  |                                                       │                     |
  |                                                       ▼                     |
  |                                              1 GB DDR3 SDRAM Memory         |
  |                                            (256 MiB Reserved CMA Block)     |
  +─────────────────────────────────────────────────────────────────────────────+
```

### Memory Map & Register Offsets
| Interface | Base Address | High Address | Size | Description |
|---|---|---|---|---|
| `dma/S_AXI_LITE` | `0x40400000` | `0x4040FFFF` | 64 KiB | AXI DMA Control & Status Registers |
| `wifisdr/s_axi` | `0x43C00000` | `0x43C0FFFF` | 64 KiB | WiFiSDR Control & Diagnostic Registers |
| `dma/M_AXI_SG` | `0x00000000` | `0x3FFFFFFF` | 1 GiB | PS DDR3 DRAM (Scatter-Gather Descriptors) |
| `dma/M_AXI_S2MM`| `0x00000000` | `0x3FFFFFFF` | 1 GiB | PS DDR3 DRAM (High-Speed IQ DMA Stream) |

### WiFiSDR Control/Status Registers (`0x43C00000`)
* **Offset `0x00` - Control Register (CR)**:
  * Bit `[0]`: `cfg_test_mode_en` (1 = Enable on-chip synthetic generator, 0 = Live ESP32 GPIO)
  * Bits `[2:1]`: `cfg_test_mode_sel` (`00` = Monotonic Ramp, `01` = Complex CW Tone, `10` = PRBS Noise)
  * Bit `[4]`: `cfg_esp_rst_n` (1 = Release reset / running, 0 = Assert hardware reset on ESP32 EN pin)
  * Bits `[15:8]`: `cfg_test_rate_div` (Clock rate divider for test patterns)
  * Bit `[31]`: `soft_rst` (Software reset pulse)
* **Offset `0x04` - Status Register (SR)**:
  * Bit `[0]`: `stat_pll_locked` (1 = MMCM locked to 20 MHz ESP32 clock)
  * Bit `[1]`: `stat_crc_mismatch` (1 = CRC error detected on last frame)
  * Bit `[2]`: `stat_frame_active` (1 = Frame reception actively in progress)
* **Offset `0x08` - Frame Counter**:
  * Total number of verified 40,960-byte transmission units received.
* **Offset `0x0C` - Sequence ID**:
  * 32-bit sequence ID from the header of the most recently received transmission unit.

### High-Performance AXI DMA Architecture
* **Asynchronous Dual-Clock Bridging**:
  * `wifisdr_ip_top` outputs AXI4-Stream words synchronous to the recovered 120 MHz clock (`m_axis_aclk`).
  * `axi_dma` S2MM stream engine and master write port run at 120 MHz, supporting 64-bit wide bursts (`CONFIG.c_s2mm_burst_size = 64`).
  * `smc_hp` (AXI SmartConnect) bridges the 120 MHz S2MM write stream and the 100 MHz Scatter-Gather descriptor master into the 64-bit PS `S_AXI_HP0` slave port at 100 MHz.
  * Maximum theoretical DMA write bandwidth into DDR3 is $64 \times 120 \times 10^6 / 8 = 960\text{ MB/s}$, comfortably exceeding the 200 MB/s sample payload.
* **Fabric Interrupt**:
  * The DMA `s2mm_introut` signal connects directly to PS GIC fabric interrupt `IRQ_F2P[0]`, triggering the Linux kernel ring buffer driver upon block completion.

### Implementation & Timing Results (Zynq `xc7z010clg400-1`)
* **Timing Closure**:
  * **WNS = +0.265 ns** (Setup slack met)
  * **WHS = +0.020 ns** (Hold slack met)
  * Zero timing violations across all clock nets.
* **Resource Utilization**:
  * Slice LUTs: 5,203 / 17,600 (29.56%)
  * Slice Registers: 8,395 / 35,200 (23.85%)
  * BRAM / Distributed RAM: 635 LUTRAMs (10.58%)
  * Available headroom: >70% of PL resources remaining.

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

---

## 6. Implementation Notes, Timing Closure & Hardware Quirks

During the RTL and Block Design integration in Vivado 2026.1, several critical timing, CDC, and IP integrator behaviors were reverse-engineered and resolved:

### 1. CDC FIFO Combinatorial Feedback Loop (`[DRC LUTLP-1]`)
* **Symptom**: `write_bitstream` failed with DRC error `LUTLP-1: Combinatorial loop detected through LUT pin wr_full`.
* **Root Cause**:
  In standard textbook Gray-code FIFO implementations, the write-full flag is often computed speculatively using `wr_gray_next`:
  $$\text{wr\_full} = (\text{wr\_gray\_next} == \{\sim\text{rd\_gray\_sync2}[\dots], \text{rd\_gray\_sync2}[\dots]\})$$
  However, `wr_gray_next` was derived from `wr_bin_next = wr_bin + (wr_en & \sim wr\_full)`. Because `wr_full` gated `wr_bin_next`, which computed `wr_gray_next`, which drove `wr_full`, a circular combinatorial path was synthesized through the LUT network.
* **Resolution**:
  Evaluate `wr_full` using the **registered** Gray pointer `wr_gray` against `rd_gray_sync2`. The write pointer increment is un-gated (`wr_bin_next = wr_bin + 1'b1`), and the write enable to the distributed RAM write port is gated cleanly by `wr_en & ~wr_full`. This breaks the feedback cycle completely without degrading FIFO throughput.

### 2. Multi-Clock Cross-Domain Static Timing Analysis
* **Symptom**: Implementation initially failed with severe setup slack violations: `WNS = -6.115 ns`.
* **Root Cause**:
  The Processing System outputs `clk_fpga_0` at 100 MHz (period 10.0 ns), while the PL MMCM generates `clk1_unbuf` / `clk_120m` at 120 MHz (period 8.333 ns) locked to the forwarded 20 MHz ESP32 input.
  Because both clocks were defined in the timing engine without explicit relationship definitions, Vivado assumed a common synchronous origin and timed cross-domain paths against their beat frequency ($\gcd(10.0, 8.333) = 1.667\text{ ns}$ minimum edge separation).
* **Resolution**:
  Added explicit asynchronous clock grouping in `fpga/constraints/microzed_wifisdr.xdc`:
  ```tcl
  set_clock_groups -asynchronous \
      -group [get_clocks -include_generated_clocks clk_fpga_0] \
      -group [get_clocks -include_generated_clocks clk_20m]
  ```
  This instructs Vivado to disregard synchronous phase relationships between the domains. All crossings are bridged using AXI SmartConnect asynchronous converters and Gray-coded CDC FIFOs, yielding **positive timing slack** across the entire device (`WNS = +0.265 ns`, `WHS = +0.020 ns`).

### 3. RTL IP Packaging & Interface Attributes for IP Integrator
* **Behavior**:
  When instantiating top-level RTL modules in a Vivado block design (`create_bd_cell -type module`), IP Integrator requires explicit interface association attributes on port declarations:
  ```verilog
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TDATA" *)
  output wire [31:0] m_axis_tdata,
  (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME m_axis, ASSOCIATED_BUSIF m_axis, FREQ_HZ 120000000" *)
  input  wire        m_axis_aclk
  ```
  Omitting `ASSOCIATED_BUSIF` or `FREQ_HZ` causes IP Integrator to issue critical clock association warnings and prevents SmartConnect from configuring the correct asynchronous clock conversion bridges.

### 4. AXI DMA Scatter-Gather & HP0 Burst Efficiency
* The `axi_dma` IP must be configured with `CONFIG.c_s2mm_burst_size = 64` (matching the 64-bit HP0 data bus width).
* With 64-byte burst beats at 120 MHz, memory bus efficiency into PS DDR3 reaches up to $960\text{ MB/s}$, comfortably supporting the continuous 200 MB/s raw IQ transfer without throttling or dropping samples in the PL FIFO.

