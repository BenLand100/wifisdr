# WiFiSDR Technical Documentation Index

Welcome to the technical documentation repository for the **WiFiSDR** project. All reverse-engineered hardware specifications, firmware internals, gateware architectures, timing constraints, and host driver designs are documented here as the single source of truth.

---

## Documentation Directory Map

| Document | Primary Domain | Key Topics Covered |
|---|---|---|
| [`ESP32S3_RADIO_SDR.md`](ESP32S3_RADIO_SDR.md) | ESP32-S3 RF, Baseband & SDR | Undocumented radio registers, raw 80 MSPS I/Q ADC dump engine, wideband 1.84–2.79 GHz LO tuning, 5/6 LO mode, capacitor sweep, PBUS/AGC gain staging, polar modulation & CW TX, test modes |
| [`ESP32S3_FIRMWARE_AND_BUILD.md`](ESP32S3_FIRMWARE_AND_BUILD.md) | ESP32 Firmware Internals | Dual-core synchronization, L1 SRAM bank partitioning (`memory.ld`), SIMD assembly kernel (`transmit.S`), autonomous I2S 20 MHz forwarded clock |
| [`HARDWARE_MICROZED_MBCC.md`](HARDWARE_MICROZED_MBCC.md) | Zynq Carrier & Power Rails | MicroZed SOM, MBCC-BK0 carrier card pinouts (Headers J4/J5), 3.3V `VCCO` jumper configuration, power distribution |
| [`HARDWARE_WIRING.md`](HARDWARE_WIRING.md) | Interconnect & Pin Mapping | 16-bit parallel bus pin assignments, MRCC dedicated clock routing (GPIO 41 to Bank 34), length matching, grounding rules |
| [`FPGA_AND_STREAMING_ARCHITECTURE.md`](FPGA_AND_STREAMING_ARCHITECTURE.md) | Zynq PL & Block Design | MMCM clock multiplication (240/120 MHz), Gray CDC FIFO, depacker, AXI DMA SG S2MM bursts into HP0, timing closure (+0.265 ns WNS), implementation quirks |
| [`LINUX_HOST_AND_STREAMING.md`](LINUX_HOST_AND_STREAMING.md) | PS Linux OS & Software | 256 MiB contiguous DMA memory carveout, UIO drivers, circular ring buffer manager, CLI tools (`wifisdr-ctl`, `wifisdr-capture`, `wifisdr-diag`), `rtl_tcp` server daemon |
| [`MICROZED_BOOT_AND_ROOTFS_GUIDE.md`](MICROZED_BOOT_AND_ROOTFS_GUIDE.md) | MicroZed OS & RootFS Deployment | Pre-built BSP sources, Buildroot (`zynq_microzed_defconfig`), PetaLinux workflow, `BOOT.BIN` packaging via BootGen, SD boot jumpers |
| [`ESP32_FLASHING_GUIDE.md`](ESP32_FLASHING_GUIDE.md) | ESP32 Flashing & JTAG Guide | Local USB CDC and remote headless network flashing protocols via PL boot strapping |
| [`SCRIPTS_AND_TOOLING.md`](SCRIPTS_AND_TOOLING.md) | Automation & Helper Scripts | Unified reference for all execution, build, flash, simulation, and verification scripts |

---

## Quick Reference: Hardware Architecture & Memory Map

```
+───────────────────────────────────────────────────────────────+
|                  MicroZed Zynq-7000 Memory Map                |
+───────────────────────────────────────────────────────────────+
| 0x0000_0000 - 0x2FFF_FFFF | Linux OS & Applications (768 MiB) |
| 0x3000_0000 - 0x3000_FFFF | AXI DMA SG Descriptors (64 KiB)   |
| 0x3001_0000 - 0x3FFF_FFFF | Uncached Cyclic DMA Ring (255.9 M)|
+───────────────────────────+───────────────────────────────────+
| 0x4040_0000 - 0x4040_FFFF | AXI DMA S2MM Engine (64 KiB)      |
| 0x43C0_0000 - 0x43C0_FFFF | WiFiSDR Control Registers (64 KiB)|
+───────────────────────────────────────────────────────────────+
```

---

## Quick Reference: CLI Commands on MicroZed Host

```bash
# Check PL lock status and frame diagnostics
wifisdr-ctl --status

# Select synthetic test patterns (Ramp, CW Sinusoid, PRBS)
wifisdr-ctl --ramp --div 2
wifisdr-ctl --tone
wifisdr-ctl --prbs

# Switch back to live ESP32-S3 radio reception
wifisdr-ctl --live

# Capture frames and verify packet integrity (headers, sequences, trailers)
wifisdr-capture --count 500 --verify

# Run automated system diagnostic self-test
wifisdr-diag

# Start rtl_tcp network streaming server for SDR++, GQRX, GNU Radio
rtl_tcp_server --port 1234
```
