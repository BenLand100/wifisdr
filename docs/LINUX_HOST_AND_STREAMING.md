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

## 3. Remote Access, Networking & System Initialization

The system startup script ([`os/scripts/init_wifisdr.sh`](../os/scripts/init_wifisdr.sh)) automates runtime environment configuration:

1. **CPU Frequency Governor**:
   - Forces `performance` governor on both Cortex-A9 cores (`/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor`).
   - Prevents dynamic voltage/frequency scaling latency hiccups during high-bandwidth burst transfers.
2. **Network Auto-Configuration**:
   - Probes `eth0` with `udhcpc` for DHCP lease.
   - Falls back automatically to static IP `192.168.1.100` (`255.255.255.0`) if no DHCP server answers.
3. **SSH Access**:
   - Launches Dropbear SSH server on TCP port 22 (`dropbear -B -R`).
   - Root login is enabled by default for terminal debugging and running CLI tools remotely.
4. **Hardware Permissions**:
   - Sets read/write permissions on `/dev/uio*` and `/dev/mem` for unprivileged user execution.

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
* **Serial Control Bus & Standby Lifecycle**:
  - The ESP32-S3 powers up in a quiet **STANDBY** (off) state with RF front-end unpowered to save power and prevent bus contention during FPGA boot.
  - Upon SDR client connection, `rtl_tcp_server` sends `START\n` over UART (`/dev/ttyPS1` or USB serial), commanding the ESP32 to power on the 2.4 GHz radio, turn on the 20 MHz clock on GPIO 41, and start streaming.
  - Upon client disconnect or daemon termination, `rtl_tcp_server` sends `STOP\n`, safely returning the ESP32 to low-power standby.
* **Command Translation**:
  - `0x01` (Set Center Frequency): Formats UART command `FREQ <hz>` to the ESP32 radio controller.
  - `0x02` (Set Sample Rate): Adjusts PL rate divider and decimation settings.
  - `0x04` (Set Tuner Gain): Formats UART command `GAIN <tenth_db>` to the ESP32 radio controller.
* **Dual Output Modes**:
  - **Standard RTL-SDR Mode (8-bit Unsigned IQ)**:
    - Converts 16-bit signed IQ samples to unsigned 8-bit bytes: `u8 = (s16 >> 8) + 128`.
    - 100% plug-and-play compatible with SDR++, GQRX, SDR#, WebSDR, and GNU Radio (`gr-osmosdr`).
  - **Native 16-bit Signed Mode (`--raw16`)**:
    - Emits raw 16-bit signed IQ words directly for custom high-dynamic-range processing.
* **Resilient Non-Blocking Streaming**:
  - Client disconnects or network hiccups do not stall or hang the PL DMA ring buffer.
