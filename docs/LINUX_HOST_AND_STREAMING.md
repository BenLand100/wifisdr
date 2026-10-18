# Linux OS, Host Driver & rtl_tcp Streaming Architecture

This document specifies the software architecture, memory mapping, Linux kernel configuration, CLI verification tools, and `rtl_tcp` network streaming protocol for the Zynq-7000 PS (Cortex-A9) host on the MicroZed development board.

---

## 1. Physical Memory Map & Continuous DMA Buffers

The MicroZed board is populated with 1 GiB (1024 MiB) of DDR3 SDRAM (`0x00000000` to `0x3FFFFFFF`). To guarantee real-time 80 MSPS zero-copy DMA streaming without kernel paging stalls or TLB thrashing, the upper 256 MiB is carved out in the Device Tree (`os/devicetree/system-user.dtsi`):

```
+───────────────────────────────────────────────────────────────+ 0x00000000
|                                                               |
|             Linux Kernel & Operating System Memory            |
|                           (768 MiB)                           |
|                                                               |
+───────────────────────────────────────────────────────────────+ 0x30000000
| AXI DMA Scatter-Gather Descriptors (512 x 64 B = 32 KiB)      |
+───────────────────────────────────────────────────────────────+ 0x30010000
|                                                               |
|        High-Speed Cyclic DMA Ring Buffers (~255.9 MiB)        |
|        (512 x 40,960-byte transmission units = 20.97 MiB      |
|         active ring, expandable up to 6,500 units)            |
|                                                               |
+───────────────────────────────────────────────────────────────+ 0x3FFFFFFF
```

### Device Tree Node (`os/devicetree/system-user.dtsi`)
```dts
reserved-memory {
    #address-cells = <1>;
    #size-cells = <1>;
    ranges;

    dma_reserved: buffer@30000000 {
        compatible = "shared-dma-pool";
        no-map;
        reg = <0x30000000 0x10000000>; /* 256 MiB */
    };
};
```
The `no-map;` attribute instructs the Linux kernel not to create virtual page tables for this physical range, enabling user-space drivers (`host/lib/dma_ring.c`) to map it via `mmap()` with `O_SYNC` for uncached, non-coherent hardware access.

---

## 2. AXI DMA Scatter-Gather Cyclic Engine

The Xilinx AXI DMA IP (`0x40400000`) is configured for **Scatter-Gather S2MM cyclic transfer**:
* **64-Byte Descriptors**:
  * `nxtdesc`: Physical address of the next descriptor (descriptor $N-1$ points back to descriptor 0).
  * `buffer_address`: Physical address of the corresponding buffer block (`0x30010000 + i * 40960`).
  * `control`: `40960` bytes (exact size of one complete WiFiSDR transmission unit).
  * `status`: Bit 31 (`AXI_DMA_DESC_STAT_COMPLETED`) is asserted by the DMA engine when the packet has been written into DDR3.
* **Autonomous Cycling**: Once the `CURDESC` and `TAILDESC` registers are programmed, the PL DMA engine continues writing packets indefinitely without requiring CPU descriptor replenishment.
* **Overrun & Latency Protection**:
  * With 512 descriptors, the circular buffer holds over **100 milliseconds** of raw 80 MSPS data.
  * The user-space consumer thread checks `status & (1 << 31)` to acquire buffers, clears the status word, and advances the tail index.

---

## 3. Remote Access, Networking & System Initialization (On-Boot)

The system startup script ([`os/scripts/init_wifisdr.sh`](../os/scripts/init_wifisdr.sh)), deployed as SysV service `/etc/init.d/S90wifisdr`, automates complete target hardware initialization and daemon management on boot:

1. **CPU Frequency Governor**:
   - Forces `performance` governor on both Cortex-A9 cores (`/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor`).
   - Prevents dynamic voltage/frequency scaling latency hiccups during high-bandwidth burst transfers.
2. **UIO & Hardware Permissions**:
   - Loads the `uio_pdrv_genirq` driver and sets read/write permissions on `/dev/uio*` and `/dev/mem` for zero-copy DMA access.
3. **Network Auto-Configuration & SSH**:
   - Probes `eth0` with `udhcpc` for DHCP lease (MicroZed fixed MAC `00:0a:35:a0:f2:b8`, acquiring IP e.g. `192.168.1.215`).
   - Falls back automatically to static IP `192.168.1.100` (`255.255.255.0`) if no DHCP server answers.
   - Ensures Dropbear SSH server is active on TCP port 22 (`dropbear -B -R`).
4. **ESP32-S3 Hardware Link Initialization (`/dev/ttyPS1`)**:
   - Pings ESP32 over `/dev/ttyPS1` via `wifisdr-ctl --esp-ping`.
   - If unresponsive, automatically pulses the active-low hardware reset line (`wifisdr-ctl --esp-reset` driving PL pin `U13` $\rightarrow$ ESP32 `EN`), allowing 1.2 seconds for PHY calibration.
   - Commands ESP32 into continuous 80 MSPS streaming via `wifisdr-ctl --esp-start`.
   - Verifies streaming status (`wifisdr-ctl --esp-status`) and MMCM PLL lock (`wifisdr-ctl --status`).
5. **Background `rtl_tcp_server` Daemon Startup**:
   - Launches `/usr/bin/rtl_tcp_server -a 0.0.0.0 -p 1234 -u /dev/ttyPS1` via `start-stop-daemon`.
   - Tracks daemon PID in `/var/run/rtl_tcp_server.pid` and logs operational events to `/var/log/rtl_tcp.log`.
   - Leaves port `1234` open and listening on all interfaces immediately upon boot for SoapySDR, SDR++, and GQRX clients.
6. **Service Management**:
   - `/etc/init.d/S90wifisdr start`: initializes hardware, puts ESP32 in streaming mode, starts daemon.
   - `/etc/init.d/S90wifisdr stop`: terminates daemon and sends `STOP` to ESP32.
   - `/etc/init.d/S90wifisdr status`: displays daemon PID, IP address, ESP32 status, and PL diagnostics.
   - `/etc/init.d/S90wifisdr restart`: cleanly bounces all services.

---

## 4. CLI Verification & Diagnostic Suite

All host utilities are compiled into [`host/bin/`](../host/bin/):

### 1. `wifisdr-ctl` (PL Register Control & Inspection)
* **Purpose**: Inspect hardware status, reset PL depacker, and select synthetic test patterns.
* **Usage**:
  ```bash
  # Check hardware status (MMCM lock, CRC errors, frame counter, active mode)
  wifisdr-ctl --status

  # Switch to live ESP32-S3 radio reception
  wifisdr-ctl --live

  # Switch to synthetic monotonic ramp generator with rate divider 4
  wifisdr-ctl --ramp --div 4

  # Switch to synthetic complex CW sinusoid generator
  wifisdr-ctl --tone

  # Switch to synthetic PRBS noise generator
  wifisdr-ctl --prbs

  # Reset depacker and FIFOs
  wifisdr-ctl --reset

  # Hardware pulse reset to ESP32 EN/CHIP_PU pin (reboots ESP32)
  wifisdr-ctl --esp-reset

  # Hold ESP32 in hardware reset (button pressed)
  wifisdr-ctl --esp-hold

  # Release ESP32 hardware reset (button released)
  wifisdr-ctl --esp-release

  # Send PING to ESP32 over /dev/ttyPS1 and verify PONG
  wifisdr-ctl --esp-ping

  # Query ESP32 radio status (streaming state, carrier frequency, lock, cap, gain)
  wifisdr-ctl --esp-status

  # Command ESP32 to enter continuous 80 MSPS streaming
  wifisdr-ctl --esp-start

  # Command ESP32 to stop streaming
  wifisdr-ctl --esp-stop

  # Tune ESP32 RF center frequency (e.g. 2.412 GHz)
  wifisdr-ctl --esp-freq 2412000000

  # Set ESP32 analog gain code (0..63)
  wifisdr-ctl --esp-gain 48

  # Configure hardware multi-rate decimation factor (1=80M, 2=40M, 4=20M, 8=10M...)
  wifisdr-ctl --decim 4

  # Send arbitrary ASCII command to ESP32 UART
  wifisdr-ctl --esp-cmd "STATUS"
  ```

### 2. `wifisdr-capture` (High-Speed DMA Stream Capture & Validator)
* **Purpose**: Stream packets directly from the DMA ring buffer, measure throughput, verify transmission unit headers (`0xA55A_XXXX`), monitor sequence continuity, and check frame trailers (`0x55AA55AA`).
* **Usage**:
  ```bash
  # Capture 500 frames and perform deep packet integrity verification
  wifisdr-capture --count 500 --verify

  # Capture continuous raw IQ samples to a file
  wifisdr-capture --count 0 --out /tmp/capture_80msps.raw

  # Pipe raw IQ samples to stdout for external DSP tools
  wifisdr-capture --count 100 --out - | csdr ...
  ```

### 3. `wifisdr-diag` (Hardware Self-Test & Diagnostic)
* **Purpose**: Automated end-to-end sanity test.
* **Checks Executed**:
  1. Verifies register read/write accessibility via `/dev/mem` / UIO.
  2. Programs Monotonic Ramp pattern and verifies $+1$ step continuity across consecutive sample words.
  3. Programs Complex CW Sinusoid pattern and measures RMS signal power to verify carrier presence.
  4. Programs PRBS noise pattern and verifies non-zero random distribution.
  5. Restores original configuration and outputs a formatted `PASS`/`FAIL` summary.

---

## 5. `rtl_tcp` Network SDR Server Daemon

The network streaming daemon ([`host/server/rtl_tcp_server.c`](../host/server/rtl_tcp_server.c)) implements standard RTL-SDR TCP protocol:

* **Default Listening Port**: `1234` (binds to `0.0.0.0`).
* **Handshake**:
  - Emits 12-byte header upon client connection:
    - 4 bytes: `"RTL0"` magic identifier.
    - 4 bytes: Tuner Type (`RTLSDR_TUNER_R820T = 5`).
    - 4 bytes: Supported gain step count (`29`).
* **Serial Control Bus & On-Demand Streaming Lifecycle**:
  - Automatically started on boot via `/etc/init.d/S90wifisdr` with `--uart /dev/ttyPS1`, leaving ESP32 and AXI DMA in standby mode (`streaming=0`).
  - **Client Connect**: When an SDR client (e.g., SDR++, GQRX) connects to port 1234:
    - Resets FPGA PL FIFOs and depacker via `wifisdr_ctrl_reset()`.
    - Initializes and arms AXI DMA Scatter-Gather cyclic ring via `dma_ring_start()`.
    - Commands ESP32-S3 over UART (`START`) to begin active dual-core streaming.
  - **Client Disconnect**: When the client closes the TCP connection:
    - Sets `client_active = false` and terminates client worker threads cleanly without hangs.
    - Sends `STOP` to ESP32 over UART, returning radio to idle standby.
    - Halts AXI DMA engine (`dma_ring_stop()`) and flushes FPGA FIFOs.
    - Eliminates ring buffer exhaustion and DMA deadlocks that occur if the pipeline runs indefinitely with no network consumer.
* **Network Socket Hardening, Decoupled TX Queue & 8-Word AXI Burst Copy**:
  - `TCP_NODELAY = 1`: Disables Nagle's algorithm to eliminate network buffering latency.
  - `SO_SNDBUF = 8 MiB`: Kernel socket send buffer backed by `sysctl -w net.core.wmem_max=16777216` to smooth network jitter and bursty GUI client reads.
  - **Decoupled Producer-Consumer Ring Queue (`TX_QUEUE_SLOTS = 512`, 16 MiB)**: Separates DMA buffer acquisition and DSP filtering (`serve_client` producer) from TCP socket transmission (`client_tx_worker` consumer) so transient network backpressure never stalls AXI DMA acquisition.
  - **Batched Contiguous Transmission**: `client_tx_worker` inspects the ring queue and dispatches batches of up to 16 contiguous slots (512 KiB) in a single `send()` syscall, reducing kernel context switches and mutex acquisitions by up to 16x.
  - **8-Word (`ldmia` / `stmia`) AXI Burst Copy (`fast_axi_burst_copy`)**: Reads uncached `/dev/mem` (`O_SYNC`) DMA buffers in 32-byte (8-word) AXI bursts into a 4 KiB L1-cached stack chunk prior to DSP processing.
  - **ARM Cortex-A9 NEON SIMD Vectorization (`neon_convert_iq_8bit` / `neon_convert_iq_16bit`)**:
    - Processes 8 complex samples per iteration using `vld2q_s16` (auto-deinterleaving), `vsubq_s16` (DC subtraction), `vqrshrun_n_s16` (saturating rounding narrow to uint8), and `vst2_u8` (interleaved byte write).
    - Uses a balanced 8-lane bias vector `{512, 511, 512, 511, 512, 511, 512, 511}` to cancel integer rounding bias, driving DC prominence down to **-10.4 dB below the noise floor** with zero center spike.
    - Achieves **78.33 MSPS (156.66 MB/s)** pure NEON throughput and **47.46 MSPS (94.93 MB/s)** combined uncached DMA + NEON throughput on a 667 MHz Cortex-A9 core.
  - **Expanded DMA Ring Capacity**: 1024 Scatter-Gather descriptors (67.11 MiB buffer), providing > 800 ms of hardware absorption buffer against transient Linux scheduling latencies.
* **Hardware PL Multi-Rate Decimation (`wifisdr_decimator.v`)**:
  - In `CAPTURE_MODE_LIVE_RADIO`, the base incoming rate into the PL decimator is **60.000 MSPS** (40 MHz crystal $\times 1.5$):
    - $3\times$: 20.000 MSPS (Full 20 MHz Wi-Fi channel, 40.0 MB/s wire rate)
    - $6\times$: 10.000 MSPS (10 MHz slice, 20.0 MB/s wire rate)
    - $12\times$: 5.000 MSPS (5 MHz slice, 10.0 MB/s wire rate)
    - $24\times$: 2.500 MSPS (RTL-SDR standard client rate, 5.0 MB/s wire rate)
    - $30\times$: 2.000 MSPS (2.0 MHz slice, 4.0 MB/s wire rate)
    - $60\times$: 1.000 MSPS (1.0 MHz narrowband slice, 2.0 MB/s wire rate)
  - Decimation is performed entirely in PL gateware using a 22-bit boxcar accumulator and Q16 reciprocal multiplier mapped directly into DSP48E1 MAC slices.
* **Rate-Adaptive 32-Bit Q14 High-Pass Filter**:
  - Direct-conversion zero-IF mixing generates both static LO leakage at 0 Hz and a $\pm 20\text{ kHz}$ homodyne $1/f$ flicker mound (+26.8 dB above the thermal floor).
  - `rtl_tcp_server` implements a 32-bit Q14 single-pole high-pass filter ($f_c \approx 25\text{ kHz}$, `hpf_shift = 4` at 2.5 MSPS, `5` at 5 MSPS, `6` at 10 MSPS, `7` at 20 MSPS, `8` at 30 MSPS+):
    $$dc\_mean\_i \mathrel{+}= ((xi \ll 14) - dc\_mean\_i) \gg \text{hpf\_shift}$$
    $$yi = xi - ((dc\_mean\_i + 8192) \gg 14)$$
  - Eliminates both the static DC spike and the $\pm 20\text{ kHz}$ homodyne flicker mound (`Max Prominence < 0.6 dB`) while keeping the mean 8-bit unsigned output at exactly `128.00`.
* **Stall & Ring Overrun Recovery**:
  - Dynamic DMA ring reset (`dma_ring_reset()`): If consumer drops behind and AXI DMA exhausts descriptors, the ring resets descriptor statuses and restarts DMA.
  - Consecutive Timeout Recovery: After 10 consecutive DMA timeouts (1000 ms), the server triggers an FPGA FIFO flush (`wifisdr_ctrl_reset()`) and DMA re-arm to clear any PL stall.
* **Command Translation**:
  - `0x01` (Set Center Frequency): Formats UART command `FREQ <hz>` to the ESP32 radio controller, thread-safe with dedicated mutex and a 50 ms quiet-period debouncing worker.
  - `0x02` (Set Sample Rate): Dynamically programs hardware decimation factor via AXI-Lite register `CR[23:16]` from the 60.0 MHz base clock.
  - `0x03` (Set Gain Mode): Toggles between Auto (`param = 0`, sets nominal +9.7 dB reception gain) and Manual (`param = 1`).
  - `0x04` (Set Tuner Gain): Maps client tenth-dB values ($0 \dots 496$) through the calibrated 29-step monotonic lookup table `s_r820t_to_esp_gain` and sends `GAIN <g>` to ESP32.
  - `0x08` (Set AGC Mode): On AGC enable (`param != 0`), sets nominal +9.7 dB reception gain (step 25, code 48).
  - `0x0D` (Set Tuner Gain by Index): Maps discrete slider index ($0 \dots 28$) directly through `s_r820t_to_esp_gain` to the corresponding hardware gain code.
* **Calibrated Monotonic Gain Staging Architecture**:
  - The internal ESP32 AGC hardware force register (`0x6001C02C`, bits `[30:24]`) is designed for 802.11n preamble correlation rather than a linear gain slider: codes $0 \dots 63$ represent an internal search tree where RF LNA gain jumps between coarse ($0, 64, 128, \dots$) and fine ($32, 96, 160, \dots$) stages, and Baseband VGA gain alternates across disparate modes.
  - Previous implementations scaled tenth-dB linearly with a flawed `if (gain_idx > 63)` check, causing gain to jump to 37 at 3.7 dB and abruptly collapse back to 10 at 7.7 dB, producing chaotic non-monotonic slider behavior in SDR++.
  - `rtl_tcp_server` maps each of the 29 standard R820T gain slider positions ($0.0 \dots 49.6\text{ dB}$) to empirically calibrated hardware codes:
    ```c
    static const uint8_t s_r820t_to_esp_gain[29] = {
         9,   4,  14,  15,  11,   8,  16,  17,  19,  32,
        30,  34,  20,  25,  36,  37,  23,  27,  29,  38,
        42,  40,  43,  45,  46,  48,  50,  52,  63
    };
    ```
  - This guarantees strictly monotonic power progression: each slider increment continuously raises received RF signal amplitude from the thermal noise floor up to full saturation with zero dips or reversals.
* **Dual Output Modes**:
  - **Standard RTL-SDR Mode (8-bit Unsigned IQ)**:
    - Converts DC-filtered 16-bit signed IQ samples to unsigned 8-bit bytes: `u8 = ((y + 2) >> 2) + 128` (with $[0, 255]$ clamping).
    - 100% plug-and-play compatible with SDR++, GQRX, SDR#, WebSDR, and GNU Radio (`gr-osmosdr`).
  - **Native 16-bit Signed Mode (`--raw16`)**:
    - Emits raw 16-bit signed IQ words directly for custom high-dynamic-range processing.

---

## 6. SoapySDR Architecture & Remote Client Operation

WiFiSDR supports two pathways for remote host connectivity over Ethernet:

### 1. Native `SoapyWiFiSDR` Driver (`host/soapy/`)
* **Driver Key**: `driver=wifisdr`
* **Features**: Exposes full 16-bit dynamic range, hardware gain stages (LNA/VGA), and direct control.
* **Probing**:
  ```bash
  # Probe default MicroZed target (192.168.1.215:1234)
  SoapySDRUtil --probe="driver=wifisdr"

  # Probe explicit host IP
  SoapySDRUtil --probe="driver=wifisdr,host=192.168.1.215"
  ```

### 2. Standard `SoapyRTLSDR` Plugin
* **Driver Key**: `driver=rtlsdr`
* **Features**: Connects to the standard RTL-TCP network protocol server exposed by MicroZed.
* **Probing**:
  ```bash
  SoapySDRUtil --probe="driver=rtlsdr,rtl_tcp=192.168.1.215:1234"
  ```

### 3. Client SDR Software Configuration
* **SDR++**: Select Source `RTL-SDR (Network)`, set Host to `192.168.1.215`, Port `1234`. Or select Source `SoapySDR` with driver `wifisdr`.
* **GQRX**: Device String: `rtl_tcp=192.168.1.215:1234`.
* **GNU Radio**: Use `RTL-SDR Source` block with device argument `rtl_tcp=192.168.1.215:1234`.
