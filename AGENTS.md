# WiFiSDR Agent Guidelines & Protocols

This document defines mandatory protocols for Antigravity and any other AI agents working on the **WiFiSDR** repository.

---

## 1. Continuous Technical Documentation (`docs/`)
* **Mandate**: Whenever you discover, confirm, or reverse-engineer technical details (hardware pins, voltage rails, timing budgets, protocol formats, register sequences, build quirks), you **must** immediately record or update them in dedicated markdown documents under the [`docs/`](docs/) directory.
* **Keep Docs Easy to Reference**: Organize documentation by domain (e.g., `docs/ESP32S3_RADIO_SDR.md`, `docs/HARDWARE_MICROZED_MBCC.md`, `docs/FPGA_AND_STREAMING_ARCHITECTURE.md`).
* **Preserve Explanations**: Do not rely solely on code comments or chat history. Persistent markdown documentation in `docs/` is the single source of truth for all agents and human collaborators.

---

## 2. Step-by-Step Plan Execution (`PLAN.md`)
* **Reference**: Always reference [`PLAN.md`](PLAN.md) before starting any task.
* **One Step at a Time**: Nominally execute **one step at a time** and stop for user review/verification before proceeding to the next step, unless explicitly instructed otherwise.
* **Update Status**: Keep [`PLAN.md`](PLAN.md) updated as steps are completed, blocked, or modified.

---

## 3. Git Commit Strategy & Clean Repository
* **Commit Per Step**: Create a focused, descriptive Git commit at the completion of each step in [`PLAN.md`](PLAN.md).
* **Track Only Necessary Source Artifacts**:
  * **Track**: Hand-written HDL (`.v`, `.sv`), constraints (`.xdc`), build scripts (`.tcl`, `.sh`, `Makefile`), source code (`.c`, `.h`, `.S`), and documentation (`.md`).
  * **Never Track**: Generated Vivado project caches, `.runs`, `.Xil`, `.dcp`, `.jou`, `.log`, `.bit`, `.bin`, `.elf`, or compiler intermediate files.
  * All gateware must be 100% reproducible via headless Vivado TCL scripts.

---

## 4. Hardware Safety & Architecture Invariants
* **Bank Voltage (`VCCO`)**: Verify that MicroZed Bank 34 / Bank 35 jumpers on the MBCC-BK0 carrier card are set to **3.3V** (`LVCMOS33`) before attaching ESP32-S3 GPIOs.
* **Clock Pinning**: The 20 MHz forwarded clock from ESP32 GPIO 41 must connect to an **MRCC P-side** pin on the Zynq PL. Never assign it to non-clock-capable I/O.
* **SRAM Bank Isolation**: ESP32 firmware on Core 0 and Core 1 must use separate L1 SRAM memory banks (configured via `memory.ld`) to prevent pipeline stalls during high-speed `wur.gpio_out` GPIO streaming.

---

## 5. Device Interaction, Control & Flashing Scripts

All interactions with target hardware (ESP32-S3 and MicroZed) must use the designated scripts in the repository.

> [!IMPORTANT]
> **Mandatory Script Invocation Rule**:
> Always execute scripts directly (e.g. `./scripts/esp_ctl.py ping`, `./scripts/zed_run.py uname -a`, `./esp32/flash.sh`).
> **NEVER invoke scripts via their interpreter commands** (do **NOT** use `python3 ./scripts/...`, `python ./scripts/...`, `bash ./scripts/...`, or `sh ./scripts/...`).
> All scripts have appropriate executable permissions (`chmod +x`) and proper shebangs (`#!/usr/bin/env python3` or `#!/usr/bin/env bash`).

### Summary Reference Table

| Target | Operation | Canonical Script | Example Invocation | Fallback / Transport |
|---|---|---|---|---|
| **ESP32-S3** | Send Commands | [`scripts/esp_ctl.py`](file:///home/benland100/Desktop/wifisdr/scripts/esp_ctl.py) | `./scripts/esp_ctl.py ping` | USB CDC / Serial (`/dev/ttyACM0`) |
| **ESP32-S3** | Flash Firmware | [`esp32/flash.sh`](file:///home/benland100/Desktop/wifisdr/esp32/flash.sh) (or [`scripts/esp_flash.sh`](file:///home/benland100/Desktop/wifisdr/scripts/esp_flash.sh)) | `./esp32/flash.sh` | Autodetects port, flashes bootloader + partition table + app |
| **ESP32-S3** | Send Files | *N/A* | Bare-metal firmware; all updates via flashing | *N/A* |
| **MicroZed** | Send Commands | [`scripts/zed_run.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_run.py) | `./scripts/zed_run.py wifisdr-ctl --status` | SSH (`root@192.168.1.217`) with auto-fallback to Serial (`/dev/ttyUSB0`) |
| **MicroZed** | Interactive Shell | [`scripts/zed_ssh.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_ssh.sh) | `./scripts/zed_ssh.sh` | Interactive SSH with Dropbear weak-crypto bypass |
| **MicroZed** | Send / Fetch Files | [`scripts/zed_cp.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_cp.py) | `./scripts/zed_cp.py host/bin/wifisdr-ctl :/usr/bin/wifisdr-ctl` | SCP with automatic fallback to Serial base64 transfer |
| **MicroZed** | Fast Network SCP | [`scripts/zed_scp.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_scp.sh) | `./scripts/zed_scp.sh outputs/wifisdr.bit :/mnt/boot/wifisdr.bit` | Network SCP with `-O` legacy protocol & auto credentials |
| **MicroZed** | Flash Bitstream (PL) | [`scripts/zed_flash_bitstream.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_flash_bitstream.sh) | `./scripts/zed_flash_bitstream.sh` | Copies to `/mnt/boot` + `/lib/firmware`, live-reloads FPGA manager |
| **MicroZed** | Flash SD Card | [`os/scripts/populate_sdcard.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/populate_sdcard.sh) | `./os/scripts/populate_sdcard.sh /media/$USER/BOOT /media/$USER/rootfs` | Populates FAT32 boot + ext4 rootfs partitions |

### Detailed Usage Guidelines

#### ESP32-S3
* **Send Commands**: Use [`scripts/esp_ctl.py`](file:///home/benland100/Desktop/wifisdr/scripts/esp_ctl.py).
  - Pinging device: `./scripts/esp_ctl.py ping`
  - Get radio status: `./scripts/esp_ctl.py status`
  - Start IQ streaming: `./scripts/esp_ctl.py start`
  - Stop IQ streaming: `./scripts/esp_ctl.py stop`
  - Tune center frequency: `./scripts/esp_ctl.py freq 2412000000`
  - Set gain index: `./scripts/esp_ctl.py gain 48`
  - Send raw ASCII command: `./scripts/esp_ctl.py raw "SET_PINS 0x1234"`
* **Flash Firmware**: Use [`esp32/flash.sh`](file:///home/benland100/Desktop/wifisdr/esp32/flash.sh) (symlinked to [`scripts/esp_flash.sh`](file:///home/benland100/Desktop/wifisdr/scripts/esp_flash.sh)).
  - Auto-detected port: `./esp32/flash.sh`
  - Specific port / baud: `./esp32/flash.sh /dev/ttyACM0 921600`
  - Flashes `bootloader.bin` at `0x0`, `partition-table.bin` at `0x8000`, and `wifisdr_esp32.bin` at `0x10000`.

#### MicroZed
* **Send Commands (Headless / Automated)**: Use [`scripts/zed_run.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_run.py).
  - Run status: `./scripts/zed_run.py wifisdr-ctl --status`
  - Run arbitrary shell command: `./scripts/zed_run.py uname -a`
  - `zed_run.py` attempts SSH connection to `192.168.1.217` first; if SSH is unavailable (e.g. inside an isolated sandbox or disconnected Ethernet), it automatically executes over serial console `/dev/ttyUSB0` with auto-login.
* **Interactive SSH Session**: Use [`scripts/zed_ssh.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_ssh.sh).
  - Interactive login: `./scripts/zed_ssh.sh`
  - Remote command: `./scripts/zed_ssh.sh "wifisdr-ctl --status"`
* **Send & Fetch Files**: Use [`scripts/zed_cp.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_cp.py) or [`scripts/zed_scp.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_scp.sh).
  - A leading `:` indicates the remote path on MicroZed.
  - Send file: `./scripts/zed_cp.py file.txt :/tmp/file.txt`
  - Fetch file: `./scripts/zed_cp.py :/tmp/stream.raw ./scratch/stream.raw`
  - [`scripts/zed_cp.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_cp.py) falls back to serial base64 chunked transfer with MD5 verification when SSH/SCP is offline.
  - [`scripts/zed_scp.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_scp.sh) provides maximum speed over network SSH.
* **Flash Bitstream (Gateware)**: Use [`scripts/zed_flash_bitstream.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_flash_bitstream.sh).
  - Deploy default `outputs/wifisdr.bit` & reload PL immediately: `./scripts/zed_flash_bitstream.sh`
  - Deploy & reboot: `./scripts/zed_flash_bitstream.sh --reboot`
  - Updates `/mnt/boot/wifisdr.bit` (persistent across cold boots via U-Boot) and `/lib/firmware/wifisdr.bit`, and reprograms the FPGA via `/sys/class/fpga_manager/fpga0/firmware`.

