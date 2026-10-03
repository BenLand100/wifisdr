# ESP32-S3 Firmware Flashing & Configuration Guide

This guide details how to build, program, and verify the bare-metal dual-core firmware on the ESP32-S3 for the WiFiSDR platform.

---

## 1. Prerequisites

### Tools
* **`esptool.py`**: Flash programming utility for Espressif chips (tested with v4.x+).
  ```bash
  pip install esptool
  ```
* **Xtensa Toolchain** (for building from source): `xtensa-esp32s3-elf-gcc` (from ESP-IDF v5.x+).
  *(If building on a PC without the toolchain, a pre-compiled binary `esp32/build/wifisdr_esp32.bin` can be flashed directly).*

---

## 2. Firmware Compilation

To compile the bare-metal firmware:
```bash
cd esp32
make
```

### Build Artifacts:
* `build/wifisdr_esp32.elf`: Complete linked ELF binary with segregated memory layout (`memory.ld`).
* `build/wifisdr_esp32.bin`: Raw flashable binary image.
* `build/wifisdr_esp32.asm`: Disassembly showing cycle-accurate SIMD transmit loops.

---

## 3. Automated Flashing with `flash.sh`

Connect your ESP32-S3 board to your host PC via its USB port (either USB-UART or native USB/JTAG).

Run the automated helper script:
```bash
./esp32/flash.sh
```

### Options & Overrides:
```bash
# Specify explicit serial port:
./esp32/flash.sh /dev/ttyUSB0

# Specify serial port and baud rate:
./esp32/flash.sh /dev/ttyACM0 460800

# Specify port, baud, and custom binary path:
./esp32/flash.sh /dev/ttyUSB0 921600 /path/to/custom_wifisdr_esp32.bin
```

---

## 4. Manual Flashing with `esptool.py`

If flashing manually:
```bash
esptool.py --chip esp32s3 \
           --port /dev/ttyUSB0 \
           --baud 921600 \
           --before default_reset \
           --after hard_reset \
           write_flash \
           --flash_mode dio \
           --flash_freq 80m \
           --flash_size detect \
           0x0 esp32/build/wifisdr_esp32.bin
```

---

## 5. Firmware Runtime Behavior & Protocol

### Standby State at Power-On
To ensure safe clock synchronization and prevent overwhelming the FPGA before DMA buffers are mapped:
* The ESP32 boots in **`STANDBY`** mode.
* The 20 MHz forwarded clock on GPIO 41 and the 16 GPIO data lanes remain quiescent.
* Core 0 and Core 1 sit in their release synchronization barrier, awaiting a UART command.

### Serial Protocol (`115200 8N1` on GPIO 44 RX / GPIO 43 TX):
Commands sent from MicroZed UART or host PC:

| Command | Action | ESP32 Response |
|---|---|---|
| `START\n` | Activates RF acquisition, starts 20 MHz clock on GPIO 41, begins SIMD streaming | `OK\n` |
| `STOP\n` | Halts streaming, silences forwarded clock, enters standby barrier | `OK\n` |
| `FREQ <hz>\n` | Retunes RF PLL (e.g., `FREQ 2412000000`) during inter-frame gap | `OK\n` or `ERR\n` |
| `PING\n` | Health-check ping | `PONG\n` |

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
