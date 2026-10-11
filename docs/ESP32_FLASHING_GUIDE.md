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

### Method D: Remote Network Flashing via MicroZed (No USB Serial Connection Required)
Because the ESP32-S3 `EN` pin (pin `U13`) and `GPIO 0` BOOT pin (pin `V13`) are connected directly to the MicroZed PL, and UART0 TX/RX (`GPIO 43/44`) are routed via EMIO UART0 to `/dev/ttyPS1`, the ESP32 can be reprogrammed completely headlessly over the network from the development host without any USB connection to the ESP32:

```bash
# 1. Automatic remote flash (auto-sequences bootloader, bridges UART, flashes at 115200 baud, reboots):
./esp32/flash.sh --remote 115200

# 2. Or let flash.sh auto-detect: if no local /dev/ttyACM* is found, it automatically defaults to the MicroZed bridge!
./esp32/flash.sh
```

#### How Remote Flashing Works Under the Hood:
1. `wifisdr-ctl --esp-bootloader` asserts `esp_boot_n` (GPIO 0 LOW) and pulses `esp_rst_n` (EN LOW then HIGH).
2. The ESP32 enters its internal ROM download bootloader.
3. `/usr/bin/esp32_uart_bridge` binds to port 5000 on the MicroZed and bridges TCP socket traffic bi-directionally to `/dev/ttyPS1`.
4. Host `esptool.py` connects to `socket://<MICROZED_IP>:5000` and writes bootloader, partition table, and app firmware images.
5. On completion, `wifisdr-ctl --esp-reset` pulses EN HIGH to reboot the ESP32 into normal application mode, and the system daemon (`/etc/init.d/S90wifisdr restart`) reclaims `/dev/ttyPS1` and restarts `rtl_tcp_server`.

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

### Hardware Reset & Bootloader Pin Control via PL
The ESP32 `EN` (`CHIP_PU`) pin is connected to MicroZed PL Pin **`U13`** (`L3P_T0_34`), and ESP32 `GPIO 0` (BOOT) is connected to MicroZed PL Pin **`V13`** (`L3N_T0_34`) on MBCC-BK0 Header `J5` (Bank 34, 3.3V).
You can control reset and bootloader modes from the MicroZed Linux host using `wifisdr-ctl`:
```bash
# Pulse hardware reset (50 ms low pulse):
wifisdr-ctl --esp-reset

# Assert and hold ESP32 in reset:
wifisdr-ctl --esp-hold

# Release ESP32 from reset:
wifisdr-ctl --esp-release

# Sequence into ROM download bootloader (GPIO 0 LOW + pulse EN):
wifisdr-ctl --esp-bootloader

# Manually hold or release GPIO 0:
wifisdr-ctl --esp-boot-hold
wifisdr-ctl --esp-boot-release
```
