# ESP32-S3 Firmware Flashing & Configuration Guide

This guide details how to build, program, and verify the bare-metal dual-core firmware on the ESP32-S3 for the WiFiSDR platform.

---

## 1. Prerequisites

### Tools
* **ESP-IDF v5.x / v6.x**: Official Espressif IoT Development Framework.
  ```bash
  source /usr/share/esp-idf/export.sh
  ```
* **Hardware Port**: ESP32-S3 native USB Serial/JTAG unit (`/dev/ttyACM0`, USB ID `303a:1001`).

---

## 2. Firmware Architecture & Build System

The ESP32-S3 first-stage ROM bootloader requires an Espressif second-stage bootloader at flash offset `0x0`, a partition table at `0x8000`, and the application image at `0x10000`. Direct flashing of raw standalone binaries to `0x0` causes the ROM bootloader verification to fail, triggering the RTC Watchdog (RWDT) into a continuous 2.8-second reboot cycle.

### ESP-IDF Configuration (`sdkconfig.defaults`):
* **CPU Frequency**: 240 MHz (`CONFIG_ESP_DEFAULT_CPU_FREQ_MHZ_240=y`) — required for cycle-accurate SIMD packing at 80 MSPS.
* **Flash Configuration**: 16 MB (`CONFIG_ESPTOOLPY_FLASHSIZE_16MB=y`), DIO mode at 80 MHz.
* **Watchdogs**: Task WDT and Interrupt WDT disabled (`CONFIG_ESP_TASK_WDT_EN=n`, `CONFIG_ESP_INT_WDT=n`) to allow uninterrupted cycle-accurate transmit loops.
* **Console**: Primary console on USB Serial/JTAG (`CONFIG_ESP_CONSOLE_USB_SERIAL_JTAG=y`).

### Building from Source:
```bash
./esp32/build.sh
```
*(The `build.sh` script automatically detects `idf.py` or exports `/usr/share/esp-idf/export.sh` if needed.)*

### Build Artifacts:
* `build/bootloader/bootloader.bin`: Second-stage bootloader (flashed at `0x00000`).
* `build/partition_table/partition-table.bin`: Partition table (flashed at `0x08000`).
* `build/wifisdr_esp32.bin`: WiFiSDR dual-core application image (flashed at `0x10000`).

---

## 3. Flashing to Hardware

### Method A: Automated Flashing via `idf.py` (Recommended)
```bash
source /usr/share/esp-idf/export.sh
cd esp32
idf.py -p /dev/ttyACM0 flash
```

### Method B: Automated Flashing Helper Script `flash.sh`
```bash
./esp32/flash.sh
# Or specify explicit port:
./esp32/flash.sh /dev/ttyACM0
```

### Method C: Direct Flashing via `esptool`
```bash
esptool --chip esp32s3 \
        --port /dev/ttyACM0 \
        --baud 460800 \
        --before default_reset \
        --after hard_reset \
        write_flash \
        --flash_mode dio \
        --flash_freq 80m \
        0x0 esp32/build/bootloader/bootloader.bin \
        0x8000 esp32/build/partition_table/partition-table.bin \
        0x10000 esp32/build/wifisdr_esp32.bin
```

> [!NOTE]
> On native USB CDC (`/dev/ttyACM0`), software reset issued by flashing tools resets the CPU into the flasher stub, but does not toggle the physical `EN` line. Press the physical **RESET** button on the ESP32-S3 board after flashing to run the application from cold boot.

---

## 5. Firmware Runtime Behavior & Protocol

### Standby State at Power-On
To ensure safe clock synchronization and prevent overwhelming the FPGA before DMA buffers are mapped:
* The ESP32 boots in **`STANDBY`** mode.
* The 20 MHz forwarded clock on GPIO 41 and the 16 GPIO data lanes remain quiescent.
* Core 0 and Core 1 sit in their release synchronization barrier, awaiting a UART command.

### Dual Console & Serial Protocol (`115200 8N1`):
The firmware concurrently polls and mirrors responses to both the **USB-Serial-JTAG** interface (`/dev/ttyACM0` from PC) and the **hardware UART0** pins (`GPIO 44 RX` / `GPIO 43 TX` from MicroZed). Commands can be sent from either channel transparently:

| Command | Action | ESP32 Response |
|---|---|---|
| `PING\n` | Health-check ping | `PONG\n` |
| `STATUS\n` | Query streaming state and sequence ID | `STATUS: streaming=<0/1> seq=<n>\n` |
| `START\n` | Activates baseband acquisition and SIMD GPIO streaming | `OK: START\n` |
| `STOP\n` | Pauses streaming, returns to low-power standby | `OK: STOP\n` |
| `FREQ <hz>\n` | Retunes RF PLL (e.g., `FREQ 2412000000`) | `OK: FREQ <hz>\n` |
| `GAIN <0..63>\n` | Sets RF receiver baseband gain | `OK: GAIN <g>\n` |

### Hardware Reset via PL (`ESP_RST_N`)
The ESP32 `EN` (`CHIP_PU`) pin is connected to MicroZed PL Pin **`U13`** (Header `J5`, Bank 34).
You can pulse or hold reset from the MicroZed Linux host using `wifisdr-ctl`:
```bash
# Pulse hardware reset (10 ms low pulse):
wifisdr-ctl --esp-reset

# Assert and hold ESP32 in reset:
wifisdr-ctl --esp-hold

# Release ESP32 from reset:
wifisdr-ctl --esp-release
```
