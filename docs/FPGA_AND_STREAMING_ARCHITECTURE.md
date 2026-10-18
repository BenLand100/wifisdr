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
  * **Payload**: 40-byte groups (each group carries 16 IQ pairs whitened by `+0x000556AA`; 32 bytes low 16 bits + 8 bytes high nibbles). Emitted in 95 cycles per group (120 MHz byte rate, `GROUP_GAP = 17`).
  * **Trailer**: 8 bytes (32-bit running checksum, 32-bit end marker `0xA5FAA96D`).

### FPGA Pipeline Stages
1. **`link_lane` (x2)**:
   * Detects the marker's falling edge to lock frame alignment.
   * Tracks the fixed 95-cycle kernel schedule (`GROUP_GAP = 17`), sampling each byte in the center of its 2-cycle hold time.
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
   * Reverses the 20-bit SIMD bus-whitening offset (`raw_pair = reorder_pair - 20'h556AA`).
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

---

## 7. Dynamic Sampling Phase & Deskew Architecture

To guarantee error-free capture across the 16 parallel GPIO pins at 240 MHz double-data rate (DDR) without PCB trace skew or temperature drift issues, the PL implements live dynamic clock phase adjustment and per-pin edge steering:

```
  PS7 AXI-Lite (100 MHz) ────────► wifisdr_ctrl_axi (Register Block)
                                       │
                        ┌──────────────┴──────────────┐
                        ▼                             ▼
               [Phase Stepper FSM]          [Data Late Edge Mask]
                        │                             │
                        ▼ (PSEN, PSINCDEC)            ▼ (Per-pin bitmask)
                 MMCME2_ADV                     link_lane (Lane 0 & 1)
             (CLKOUT0 Fine PS)               (Select Rise / Fall sample)
                        │
                        ▼
                240 MHz IDDR Clock
           (14.88 ps / step resolution)
```

### 1. Fine Dynamic Phase Stepping (DPS)
* **MMCM Feature**: `MMCME2_ADV` configured with `.CLKOUT0_USE_FINE_PS("TRUE")`.
* **Step Resolution**: $\Delta t = \frac{T_{\text{VCO}}}{56} = \frac{833.3\text{ ps}}{56} \approx 14.88\text{ ps}$ per step.
* **Scan Range**: One full 240 MHz period ($4.167\text{ ns}$) corresponds to 280 steps.
* **Safety**: DPS wraps continuously through $360^\circ$ without relocking or glitching MMCM lock status. Only `CLKOUT0` (240 MHz IDDR sampling clock) is phase shifted; core logic clocks (`CLK_120M` and `CLK_50M`) remain completely stable.

### 2. AXI-Lite Control and Status Register Map (`0x43C00000`)
| Offset | Register Name | Access | Description |
|---|---|---|---|
| `0x00` | `CR` | R/W | `[0]` Test mode en, `[2:1]` Test pattern, `[4]` ESP reset (1=Run), `[15:8]` Div, `[31]` Soft reset |
| `0x04` | `SR` | RO | `[0]` PLL locked, `[1]` CRC/integrity mismatch, `[2]` Frame active, `[16]` Phase shift busy |
| `0x08` | `FRAME_CNT` | RO | Total valid frames received |
| `0x0C` | `SEQ_ID` | RO | Last received 32-bit frame sequence number |
| `0x10` | `RAW_PINS` | RO | Instantaneous voltage on 16 GPIO pins `{Lane 1[7:0], Lane 0[7:0]}` |
| `0x14` | `REORDER_DIAG`| RO | `{lost_units[15:0], discarded_units[15:0]}` |
| `0x18` | `LINK_ERRS` | RO | `{l1_framing[7:0], l0_framing[7:0], l1_csum[7:0], l0_csum[7:0]}` |
| `0x1C` | `FIFO_DIAG` | RO | `[31]` Output FIFO overflow, `[23:0]` Discarded sample count |
| `0x20` | `PHASE_CTRL` | R/W | W: `[0]` step pulse, `[1]` inc/dec, `[2]` reset counter. R: `[15:0]` signed steps, `[16]` busy |
| `0x24` | `DATA_LATE` | R/W | `[7:0]` Lane 0 late mask, `[15:8]` Lane 1 late mask (sample falling edge on 1) |
| `0x28` | `PIN_ERR` | R/W | W: `[2:0]` pin idx, `[3]` lane sel. R: 32-bit marker bit error count |
| `0x2C` | `END_ERRS` | RO | `{lane1_end_err[15:0], lane0_end_err[15:0]}` |

### 3. Automated Eye Calibration (`scripts/wifisdr_deskew.py`)
An automated sweep tool steps the MMCM phase across 280 steps, queries link error counters, maps the zero-error eye window, and automatically centers the sampling clock in the center of the eye.
* **Calibrated Eye Window**: Error-free reception verified from Step 70 to Step 210 (140-step wide eye opening $\approx 2.08\text{ ns}$).
* **Operating Point**: Tuned to Step 190 ($\approx 2827.2\text{ ps}$, $244.3^\circ$), yielding 0 link framing errors, 0 checksum errors, and 0 dropped units.

---

## 8. Datapath Reset Isolation & Host DMA Concurrency Protection

### 1. MMCM Phase Preservation Across Soft Resets
* **Problem**: In Xilinx 7-Series FPGAs, asserting the MMCM `RST` pin resets its internal dynamic phase shift accumulator back to 0 steps, invalidating phase calibration.
* **Architecture Fix**: In `wifisdr_ip_top.v` and `wifisdr_axis_top.v`, the PLL reset (`pll_rst`) is decoupled from datapath soft resets (`cfg_soft_rst`) and tied strictly to power-up AXI bus reset (`~s_axi_aresetn`). Soft reset (`wifisdr-ctl -R` or `REG_CR[31]`) asserts `pipe_rst` to cleanly flush FIFOs, clear reorder buffers, and re-arm framing state machines while keeping the MMCM locked and preserving calibrated phase offsets.

### 2. Single-Cycle Reorder Resync Recovery
* **RTL Update**: In `reorder.v`, the desynchronization recovery logic was updated to:
  ```verilog
  wire any_present = |present;
  wire resync = any_present && (|behind) && !(|near);
  ```
  This enables single-cycle realignment to the next chronological unit if a packet is dropped or arrives interleaved, eliminating infinite discard loops.

### 3. Host Process Concurrency Protection
* **DMA Ring Buffer Locking**: `wifisdr_capture.c` acquires an exclusive non-blocking file lock (`flock(LOCK_EX | LOCK_NB)`) on `/var/run/wifisdr_dma.lock` prior to mapping AXI DMA registers and physical descriptor rings at `0x30000000`. Any concurrent execution attempt exits immediately with an error rather than corrupting DMA descriptors.

---

## 9. 80 MSPS Sustained Throughput Verification

* **Live Streaming Performance**:
  * **Sample Rate**: 80.02 - 80.09 MSPS continuous complex IQ pairs (16-bit I + 16-bit Q).
  * **Raw DMA Bandwidth**: 305.25 - 305.52 MB/s payload (320.0 MB/s physical AXI S2MM bursts).
  * **Test Duration**: Verified over 25,000 frames (1,562.44 MB) continuously captured into MicroZed PS DDR3 DRAM.
  * **Reliability Metrics**:
    * Reorder Lost Units: **0**
    * Reorder Discarded Units: **0**
    * Output FIFO Overflows: **0** (0 dropped samples)
    * Link Framing Errors: **L0 = 0, L1 = 0**
    * CRC / Integrity Violations: **0**
  * **Control Headroom**: Core 0 services USB CDC / UART commands (`PING`, `STATUS`, `RAW`) concurrently during the 20 µs idle window with zero streaming interruption.

---

## 10. FIFO Dropping Recovery & AXI DMA Backpressure Invariants

### Backpressure Interaction Between `wifisdr_axis_out` and AXI DMA
1. **FIFO Dropping Mechanism**:
   * If the host falls behind or pauses DMA descriptor updates, the AXI DMA engine deasserts `s_axis_s2mm_tready`.
   * In `wifisdr_axis_out.v`, when backpressure fills the internal output register, the module enters `dropping` state, discarding remaining beats of the current frame and asserting `pend_last`.
   * Once `tready` returns, a terminating `tlast` beat is emitted to cleanly close the in-flight DMA packet.
2. **DMA Stall & Overrun Recovery Protocol**:
   * If AXI DMA completely runs out of descriptors, the DMA channel halts in an idle/halted state with `s_axis_s2mm_tready = 0`.
   * Under this condition, resetting the host DMA engine via software (`dma_ring_reset()`) is necessary but not sufficient: the FPGA datapath register may remain stalled in `pend_last`.
   * **Mandatory Recovery Invariant**: Software must always pulse `wifisdr_ctrl_reset()` (`REG_CR[31]` asserting `pipe_rst`) whenever restarting or resetting the DMA ring. This flushes the CDC FIFO, clears the `dropping` and `pend_last` states in `wifisdr_axis_out.v`, and guarantees that the next packet received by the armed DMA descriptors begins cleanly with a valid header.

---

## 11. Multi-Rate PL Decimator & Anti-Aliasing Boxcar Filter (`wifisdr_decimator.v`)

```
   120 MHz Input Sample Mux ──► [24-bit Signed Acc] ──► [Q16 Reciprocal Mult] ──► [TLAST on 16383] ──► wifisdr_axis_out
   {mux_sample_q, mux_sample_i}           ▲                     │
                                          │                     ▼
                                   [cfg_decim_rate]      16-bit Decimated Sample
```

### 1. Architectural Motivation
The ESP32-S3 physical ADC engine streams raw baseband samples at **60.000 MSPS** (40 MHz crystal $\times 1.5$). In synthetic test modes paced by CPU cycle counting, it can sustain 80.31 MSPS. Performing software decimation and filtering on 120-160 million 16-bit values per second in user space overloaded the 667 MHz Cortex-A9 host CPU. Placing multi-rate decimation directly in the FPGA Programmable Logic eliminates host processing load, allowing the CPU to service network sockets at < 5% utilization.

### 2. Supported Rates & Exact SDR Integer Factors
The decimation factor $M \in [1..64]$ is programmed dynamically via AXI-Lite register `0x00` (`CR[23:16]`).
Because the physical radio base rate is 60.000 MSPS, all standard SDR rates are **exact integer factors**:

| `CR[23:16]` | Factor ($M$) | Q16 Reciprocal | Output Sample Rate | SDR Channel / Standard | Error |
|---|---|---|---|---|---|
| `0x00` / `0x01` | 1x (Bypass) | 65,536 | **60.00 MSPS** | Full Physical Bandwidth | 0.00% |
| `0x02` | 2x | 32,768 | **30.00 MSPS** | 30 MHz Wideband | 0.00% |
| `0x03` | 3x | 21,845 | **20.00 MSPS** | 20 MHz Wi-Fi 802.11 Channel | 0.00% |
| `0x04` | 4x | 16,384 | **15.00 MSPS** | 15 MHz LTE Channel | 0.00% |
| `0x06` | 6x | 10,923 | **10.00 MSPS** | 10 MHz Wi-Fi / LTE Channel | 0.00% |
| `0x08` | 8x | 8,192 | **7.50 MSPS** | 7.5 MHz Bandwidth | 0.00% |
| `0x0C` (`12`) | 12x | 5,461 | **5.00 MSPS** | 5 MHz Channel | 0.00% |
| `0x10` (`16`) | 16x | 4,096 | **3.75 MSPS** | 3.75 MHz Bandwidth | 0.00% |
| `0x18` (`24`) | 24x | 2,731 | **2.50 MSPS** | Standard RTL-SDR Rate | 0.00% |
| `0x1E` (`30`) | 30x | 2,185 | **2.00 MSPS** | 2.0 MHz RTL-SDR Rate | 0.00% |
| `0x20` (`32`) | 32x | 2,048 | **1.875 MSPS** | Sub-band Slice | 0.00% |
| `0x3C` (`60`) | 60x | 1,092 | **1.00 MSPS** | 1.0 MHz Narrowband | 0.00% |
| `0x40` (`64`) | 64x | 1,024 | **0.9375 MSPS**| Narrowband Slice | 0.00% |

### 3. Boxcar Anti-Aliasing & Arithmetic
- Uses dual 24-bit sign-extended accumulators for $I$ and $Q$.
- When $M$ valid samples have been accumulated, the average is calculated using a Q16 reciprocal multiplier with symmetric rounding:
  $$\text{avg} = ((\text{next\_sum} \times \text{recip\_q16}) + 32,768) \gg 16$$
- Synthesizes efficiently into a single DSP48E1 slice in Xilinx 7-series fabric, meeting timing at 120 MHz with zero pipeline stall penalty.
- Gain error is $< 0.024\%$ ($< 0.002\text{ dB}$) across all non-power-of-2 integer factors, and exactly $0.000\%$ for all power-of-2 factors.

### 4. Constant Descriptor Size Invariant
- Regardless of decimation factor ($1\times$ to $64\times$), `wifisdr_decimator.v` asserts `out_last` synchronously on the **16,384th decimated sample**.
- This guarantees that each AXI DMA S2MM Scatter-Gather descriptor always receives an exact **64 KiB packet** (`16384 samples * 4 bytes`), preserving cyclic ring buffer operation without reallocating DMA descriptors.




---

## 12. 16-Phase Time-Interleaved Sub-ADC DC Calibration Engine (`wifisdr_subadc_cal.v`)

```
   reorder out_pair ──► [Sign Extend] ──► [Stage 1: Read Acc] ──► [Stage 2: Subtract DC & Update] ──► wifisdr_decimator
   out_phase [3:0] ───────────────────────► acc[phase] ────────► acc[phase] <= acc + (err >> 9)
```

### 1. Architectural Motivation & TI-ADC Baseband Phenomenon
The physical ESP32-S3 baseband ADC is an uncalibrated 16-phase Time-Interleaved ADC (TI-ADC). In raw diagnostic baseband dump mode (`0x60033D5C`), the raw samples are read directly from SRAM prior to the modem's digital sub-ADC calibration filter. Each of the 16 sub-ADC channels exhibits an independent manufacturing DC offset mismatch (e.g. $Q = [+65, -48, -55, +18, +67, -48, -55, +25, \dots]$ LSB).

At 60.000 MSPS, these 16 offsets cycle periodically every 16 samples, producing stationary spectral comb spurs at harmonics of $60\text{ MHz} / 16 = 3.75\text{ MHz}$. When decimated downstream (e.g., by $M=24$ to 2.5 MSPS), these 3.75 MHz harmonics alias directly into prominent discrete comb lines at:
* $\pm 625.0\text{ kHz}$ ($f_s / 4 = 60\text{ MHz} / 96$)
* $\pm 937.5\text{ kHz}$ ($3 f_s / 8 = 180\text{ MHz} / 192$)
* $\pm 1.250\text{ MHz}$ ($f_s / 2$ Nyquist)

Placing software DC correction in the host daemon *after* decimation cannot remove these tones because the 24-sample boxcar accumulator mixes sub-ADC phases irregularly across decimated boundaries.

### 2. Pre-Decimation Gateware Sub-ADC Calibration
`wifisdr_subadc_cal.v` operates directly on the 60 MSPS raw samples at 120 MHz *before* `wifisdr_decimator.v`:
* **Phase Synchronism**: `reorder.v` tracks `drain_idx` initialized to `head_first[lane]`, driving `out_phase = drain_idx[3:0]`. Because the ESP32 ring buffer size (16,384 words) is an exact multiple of 16, `out_phase` remains 100% phase-aligned across circular buffer wraps and packet resyncs.
* **16 Parallel Q16.16 Accumulators**: Maintains 16 32-bit signed accumulators for $I$ and 16 for $Q$.
* **EMA Tracking Formula with Symmetric Rounding**:
  $$\text{dc\_val}[m] = (\text{acc}[m] + 32,768) \gg 16$$
  $$y[n] = x[n] - \text{dc\_val}[m]$$
  $$\text{err} = (x[n] \ll 16) - \text{acc}[m]$$
  $$\text{acc}[m] \leftarrow \text{acc}[m] + ((\text{err} + 2^{\text{SHIFT}-1}) \gg \text{SHIFT})$$
* **Configurable Time Constant**: Default `SHIFT = 9` corresponds to $\tau = 512$ samples per sub-ADC ($136.5\ \mu\text{s}$ at 60 MSPS, $f_c \approx 1.16\text{ kHz}$). Offsets converge to zero within $< 0.5\text{ ms}$.

### 3. Two-Stage Pipelining for 120 MHz Timing Closure
Because each sub-ADC channel is only visited once every 16 samples ($16 \times 8.33\text{ ns} = 133\text{ ns}$ minimum gap between identical phases), the datapath is split across 2 pipeline stages with zero data hazards:
* **Stage 1**: Registers incoming sample, reads `acc_i[in_phase]` and `acc_q[in_phase]` into pipeline registers.
* **Stage 2**: Performs 32-bit subtraction, barrel shift, accumulation update write-back, and 16-bit output saturation.
* **Timing Result**: WNS = +0.040 ns, WHS = +0.007 ns at 120.0 MHz.

### 4. AXI-Lite Register Interface (`0x30`: `SUBADC_CTRL`)
* `[0]`: `cfg_subadc_en` (1 = Enable calibration & subtraction, 0 = Bypass; default = 1).
* `[1]`: `cfg_subadc_clear` (Write 1 to clear all 16 accumulators; auto-clearing).
* `[7:4]`: `cfg_subadc_shift` (EMA shift factor 4..14; default = 9).

---

## 13. Real-Time Network Pacing, Buffer Decoupling & Homodyne Baseband Flicker Mitigation

### 1. Empirical Real-Time Pacing Deficit (Audio Stuttering Root Cause)
When connecting real-world SDR clients (e.g. SDR++, GQRX), audio demodulation consumes samples at a strict real-time rate ($2.500\text{ MSPS} \implies 5.000\text{ MB/s}$).
Live profiling of `/var/log/rtl_tcp.log` revealed that the host daemon was delivering only **1.52 to 1.80 MSPS** — an exact **28% to 39% sample starvation deficit**:
```text
[rtl_tcp stats] In: 110 pkts (1.80 MSPS), Out: 110 pkts (3.41 MB/s), Timeouts: 0, Overruns: 0
[rtl_tcp stats] In:  93 pkts (1.52 MSPS), Out:  93 pkts (2.91 MB/s), Timeouts: 0, Overruns: 0
```
This deficit empties SDR++ audio playback buffers every 50–100 ms, causing rhythmic audio stuttering and gaps.

### 2. Architecture Bottlenecks Identified
1. **Single-Threaded Synchronous Math & Network Blocking**:
   The legacy `serve_client` loop executed per-sample 64-bit integer tracking (`dc_mean_i += ((int64_t)(xi << 16) - dc_mean_i) >> 12;`) and 8-bit noise-shaping quantization inside the same thread that acquires DMA frames from `/dev/uio0`. On the 32-bit 667 MHz ARM Cortex-A9, 64-bit operations require expensive multi-instruction emulation.
2. **Synchronous Socket Blocking**:
   The default TCP send buffer (`SO_SNDBUF`) is small (~128 KiB). Whenever the SDR++ client momentarily paused to render waterfall graphics, `send()` blocked the DMA acquire thread.
3. **PL Output Dropping Cascade**:
   When the daemon blocked on `send()`, the PL output FIFO backed up. `wifisdr_axis_out.v` dropped entire 64 KiB frames (`overflow_flag = 1`), permanently destroying streaming continuity.

### 3. Decoupled Asynchronous Streaming Engine & 8-Word AXI Burst Copy
To guarantee wire-speed delivery without DMA backpressure:
* **Dedicated Network Worker Thread (`client_tx_worker`)**: Separates DMA ring acquisition from TCP socket transmission using a 128-slot (4 MiB) lock-protected circular packet queue.
* **Large Socket Send Buffers**: Configures `SO_SNDBUF = 4194304` (4 MiB) and `TCP_NODELAY = 1` to absorb GUI rendering pauses without throttling the DMA pipeline.
* **Uncached `/dev/mem` 8-Word (`ldmia` / `stmia`) AXI Burst Copy**:
  - Mapping `/dev/mem` with `O_SYNC` maps the DDR3 DMA ring (`0x30010000`) as Strongly-Ordered / Device uncached memory. Individual 32-bit loads (`ldr`) incur a ~180 ns AXI bus round-trip latency per word (~5.5 MSPS ceiling).
  - `fast_axi_burst_copy()` uses inline ARM `ldmia %[s]!, {r0-r7}` / `stmia %[d]!, {r0-r7}` instructions to issue 8-word (32-byte) AXI bursts from uncached DDR3 into a 4 KiB L1-cached stack buffer before running the 32-bit DSP loop, increasing Cortex-A9 host throughput capacity from **5.1 MSPS to 39.32 MSPS (75.0 MB/s)** — a **7.7x speedup**.
* **Non-Blocking UART & Thread Shutdown**:
  - Replaced `pthread_cancel` and `tcdrain()` with `poll()` + `shutdown(client_fd, SHUT_RDWR)` so client disconnects and reconnects never hang or deadlock mutexes.
  - On the ESP32 (`capture.c`), `send_response()` skips blocking `printf`/`fflush(stdout)` over USB JTAG while `s_streaming_active` is true, preventing Core 0 stalls when no USB CDC host is reading `/dev/ttyACM0`.

### 4. ESP32 Strict 16-Sample Invariant, SRAM Bank Isolation & SIMD Bus Whitening
1. **Strict 16-Sample Live Buffer Alignment (`esp32/main/capture.c`)**:
   - Forces `first = s_ring.start[my_bank] & ~15u`, `end = write_index & ~15u`, and `count = (end - first) & RING_MASK` in `CAPTURE_MODE_LIVE_RADIO`.
   - Because `first` and `count` are exact multiples of 16 on every unit, `head == 0` and `tail == 0` identically; zero-padding is completely eliminated and 16-phase sub-ADC calibration remains 100% phase-locked.
2. **SRAM0 / SRAM1 Instruction Bank Isolation & Loop-Wide Interrupt Masking**:
   - `transmit_lane0` is linked 100% inside Instruction-Only **SRAM0** (`0x40376E00..0x4037751E < 0x40378000`) and `transmit_lane1` is linked 100% inside **SRAM1** (`0x40378000..0x4037871E >= 0x40378000`), while `capture.c` executes from Flash ICache and `rsil 15` masks the 100 Hz FreeRTOS tick ISR across the entire streaming loop.
3. **20-Bit SIMD Bus Whitening (`+0x000556AA`) & `GPIO_DRIVE_CAP_1` Slew Control**:
   - Shifts two's complement zero-crossings (`I + 682`, `Q + 341`) via `ee.vadds.s32` in `transmit_impl.inc` and reverses via `- 20'h556AA` in `wifisdr_axis_top.v`, combined with 10 mA `GPIO_DRIVE_CAP_1` data pin drive, completely eliminating SSO ground bounce and MMCM unlock at high gain.

### 5. Direct-Conversion Homodyne 1/f Flicker Mound Mitigation
Direct-conversion (zero-IF) RF receivers exhibit prominent 1/f flicker noise and residual carrier leakage that forms a $\pm 20\text{ kHz}$ hump (+26.8 dB above floor) around DC.
* Because SDR++ auto-ranges waterfall color palettes to the peak power, this +27 dB mound suppresses legitimate over-the-air RF signals into dark blue.
* `rtl_tcp_server` implements a rate-adaptive 32-bit Q14 first-order high-pass filter ($f_c \approx 25\text{ kHz}$, `hpf_shift = 4` at 2.5 MSPS, `5` at 5 MSPS, `6` at 10 MSPS, `7` at 20 MSPS) combined with 32-bit first-order noise-shaping error feedback (`err_i`, `err_q`), flattening the passband noise floor (`Max Prominence = -21.5 dB`) and restoring full over-the-air dynamic range.

### 6. Cycle-Exact Fragment Trailer Gap Reconciliation & Decimator Timing Closure
1. **Cycle-Exact Trailer Gap Table (`link_lane.v`)**:
   - In 1-fragment units (`first + count <= 16384`), the ESP32 transmitter skips empty fragment 2 (`beqi a5, 2` taken branch + direct fall-through into `beqz a4`, taking 17 cycles) and empty fragment 3 (`j .Lfragment_loaded`, taking 18 cycles) before the 8-cycle trailer write. Total gap from last payload byte: $8 + 18 + 17 + 2 = 45$ cycles.
   - In 2-fragment units (`first + count > 16384`), fragment 2 finishes and only skips empty fragment 3 (18 cycles) plus trailer write (8 cycles) + 2 TIE pipeline latency cycles = $28$ cycles.
   - Setting `trailer_gap = fragment == 1 ? 45 : 28` aligns both 1-fragment and 2-fragment units bit-for-bit with the physical bus, eliminating Link Checksum and End Marker mismatch errors (`L0 Csum=0, L1 Csum=0, End Errors=0`).
2. **DSP48 Multi-Rate Decimator Timing Closure**:
   - Reduced the decimator accumulator from 24 bits to 22 bits (mathematically guaranteed never to overflow for $M \le 64$: $64 \times 32767 = 2,097,088 < 2^{21}$).
   - Pre-registered the Q16 reciprocal from the static AXI-Lite control register to eliminate long cross-clock control paths into the DSP48 multiplier.
   - Formulated direct DSP48E1 multiply-accumulate with symmetric rounding (`rounded_i = next_sum_i * recip_r + 40'sd32768`), achieving timing closure with `WNS = +0.137 ns` and `WHS = +0.015 ns` under the `Performance_Explore` directive.


