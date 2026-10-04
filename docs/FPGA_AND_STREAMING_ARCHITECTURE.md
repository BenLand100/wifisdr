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
  * `CLKOUT1` (80.000 MHz): `DIVIDE = 15` (Historical 80 MHz recovered clock).
  * `CLKOUT2` (50.000 MHz): `DIVIDE = 24` (Auxiliary / AXI-Lite clock).
* **Reset Synchronizer**: An active-high asynchronous reset synchronizer holds the pipeline in reset until the MMCM is locked (`LOCKED == 1`).

### Architectural Vulnerability: AXI DMA S2MM External Clock Dependency
In earlier revisions, the AXI DMA S2MM interface clock `m_axi_s2mm_aclk` and SmartConnect `aclk1` were wired to `wifisdr/m_axis_aclk` (derived from the ESP32 forwarded clock). 
* **Failure Mode**: When the ESP32 is unprogrammed, held in reset, or rebooting, the MMCM loses lock, freezing `m_axi_s2mm_aclk`. Per Xilinx PG021, AXI DMA resets require active clock edges on `m_axi_s2mm_aclk`. Quiescence on this clock causes DMA resets and SmartConnect HP0 transactions to hang indefinitely, crashing Linux user space and locking up the kernel.
* **Target Architecture**: The entire AXI DMA engine (`s_axi_lite_aclk`, `m_axi_sg_aclk`, `m_axi_s2mm_aclk`) and SmartConnect are clocked by the rock-solid on-board 100 MHz PS clock (`FCLK_CLK0`). Stream data crosses from the 240 MHz sampling domain directly into the 100 MHz PS clock domain via an XPM asynchronous FIFO (`xpm_fifo_async`), completely isolating the Zynq HP bus from external clock state.

---

## 2. Bus Deserializer & Lane Synchronization

### Architectural Vulnerability: Dual-Core Software Launch Skew
In earlier revisions, the deserializer waited for a joint 16-bit preamble: `{Lane 1, Lane 0} == 16'hA55A` (Core 1 = `0xA5`, Core 0 = `0x5A`) held for 4 samples (12 CPU cycles = 50 ns).
* **Failure Mode**: ESP32 Core 0 and Core 1 synchronize via FreeRTOS C memory spin-locks before calling assembly transmit kernels. Memory bus arbitration and cache invalidation introduce a 5 to 20 CPU cycle launch skew between the two cores. As a result, Core 0's 12-cycle preamble has already ended before Core 1's preamble arrives. The pins never equal `0xA55A` simultaneously, preventing frame start detection.
* **Target Architecture**: 
  1. **Independent Lane Preamble Detectors**: Lane 0 and Lane 1 each detect their own start delimiter independently (e.g. Lane 0 detects `0x5A`, Lane 1 detects `0xA5`).
  2. **Elastic Deskew Buffers**: Samples from each lane are written into independent elastic FIFOs. The sample pairing engine waits until *both* FIFOs contain valid data, aligning Sample 0 of I with Sample 0 of Q regardless of inter-core launch jitter.

---

## 3. CDC FIFO & Timing Closure at 240 MHz
* **Hand-Rolled CDC FIFO Limitation**: The custom behavioral FIFO in `wifisdr_cdc_fifo.v` calculates `wr_full` combinatorially and fans out across 544 slice registers, resulting in negative slack (`WNS = -0.092 ns`) under the 4.167 ns timing budget of the 240 MHz clock domain.
* **Target Architecture**: Replace with Xilinx Parameterized Macro `xpm_fifo_async` using distributed RAM primitive. XPM automatically handles Gray-code pointer synchronization, full/empty generation with register retiming, and guaranteed timing closure in 7-series PL.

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
  However, `wr_gray_next` was derived from `wr_bin_next = wr_bin + (wr_en \& \sim wr\_full)`. Because `wr_full` gated `wr_bin_next`, which computed `wr_gray_next`, which drove `wr_full`, a circular combinatorial path was synthesized through the LUT network.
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

