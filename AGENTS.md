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

| Target / Domain | Operation | Canonical Script | Example Invocation | Fallback / Transport |
|---|---|---|---|---|
| **ESP32-S3** | Send Commands | [`scripts/esp_ctl.py`](file:///home/benland100/Desktop/wifisdr/scripts/esp_ctl.py) | `./scripts/esp_ctl.py ping` | USB CDC / Serial (`/dev/ttyACM0`) or TCP bridge (`:5000`) |
| **ESP32-S3** | Flash Firmware | [`esp32/flash.sh`](file:///home/benland100/Desktop/wifisdr/esp32/flash.sh) (or [`scripts/esp_flash.sh`](file:///home/benland100/Desktop/wifisdr/scripts/esp_flash.sh)) | `./esp32/flash.sh --remote 115200`<br>`./esp32/flash.sh` | Local USB or headless TCP bridge via MicroZed PL bootloader strap (`V13`) |
| **ESP32-S3** | Build Firmware | [`esp32/build.sh`](file:///home/benland100/Desktop/wifisdr/esp32/build.sh) | `./esp32/build.sh` | ESP-IDF build with auto-sourcing of `/usr/share/esp-idf/export.sh` |
| **ESP32-S3** | Run IDF Tool | [`esp32/run_idf.sh`](file:///home/benland100/Desktop/wifisdr/esp32/run_idf.sh) | `./esp32/run_idf.sh idf.py menuconfig` | Wraps any `idf.py` command with IDF environment export |
| **MicroZed** | Send Commands | [`scripts/zed_run.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_run.py) | `./scripts/zed_run.py wifisdr-ctl --status` | SSH (`root@192.168.1.217`) with auto-fallback to Serial (`/dev/ttyUSB0`) |
| **MicroZed** | Interactive Shell | [`scripts/zed_ssh.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_ssh.sh) | `./scripts/zed_ssh.sh` | Interactive SSH with Dropbear weak-crypto bypass |
| **MicroZed** | Send / Fetch Files | [`scripts/zed_cp.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_cp.py) | `./scripts/zed_cp.py host/bin/wifisdr-ctl :/usr/bin/wifisdr-ctl` | SCP with automatic fallback to Serial base64 transfer |
| **MicroZed** | Fast Network SCP | [`scripts/zed_scp.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_scp.sh) | `./scripts/zed_scp.sh outputs/wifisdr.bit :/mnt/boot/wifisdr.bit` | Network SCP with `-O` legacy protocol & auto credentials |
| **MicroZed** | Flash Bitstream (PL) | [`scripts/zed_flash_bitstream.sh`](file:///home/benland100/Desktop/wifisdr/scripts/zed_flash_bitstream.sh) | `./scripts/zed_flash_bitstream.sh` | Copies to `/mnt/boot` + `/lib/firmware`, live-reloads FPGA manager |
| **MicroZed** | Wait for Boot | [`scripts/zed_wait.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_wait.py) | `./scripts/zed_wait.py 192.168.1.217 60` | Polls ping and SSH port 22 until online with timeout |
| **Host Tools** | Cross-Compile | [`scripts/build_host.sh`](file:///home/benland100/Desktop/wifisdr/scripts/build_host.sh) | `./scripts/build_host.sh` | Cross-compiles using Buildroot ARM GCC (`arm-linux-gcc`) |
| **Gateware** | Build Bitstream | [`scripts/build_bitstream.sh`](file:///home/benland100/Desktop/wifisdr/scripts/build_bitstream.sh) | `./scripts/build_bitstream.sh` | Headless Vivado 2026.1 synthesis, place & route batch build |
| **Gateware** | Vivado Wrapper | [`scripts/vivado.sh`](file:///home/benland100/Desktop/wifisdr/scripts/vivado.sh) | `./scripts/vivado.sh -mode batch -source ...` | Sourced environment wrapper for Vivado batch / TCL / GUI |
| **Simulation** | Pipeline Testbench | [`scripts/run_sim.sh`](file:///home/benland100/Desktop/wifisdr/scripts/run_sim.sh) | `./scripts/run_sim.sh` | Vivado XSim datapath simulation testbench |
| **Simulation** | Decimator Testbench | [`scripts/sim_decim.sh`](file:///home/benland100/Desktop/wifisdr/scripts/sim_decim.sh) | `./scripts/sim_decim.sh` | Vivado XSim multi-rate decimation testbench |
| **Gateware** | Bus Deskew Sweep | [`scripts/wifisdr_deskew.py`](file:///home/benland100/Desktop/wifisdr/scripts/wifisdr_deskew.py) | `./scripts/wifisdr_deskew.py --ip 192.168.1.217` | MMCM dynamic phase-shift eye-diagram calibration |
| **Testing** | Test RTL-TCP Client | [`scripts/test_rtltcp.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_rtltcp.py) | `./scripts/test_rtltcp.py -a 192.168.1.217 -p 1234 -b 1048576` | Handshake, tuning, sample rate, and streaming integrity test |
| **Testing** | Stream & DC Analyzer| [`scripts/analyze_stream.py`](file:///home/benland100/Desktop/wifisdr/scripts/analyze_stream.py) | `./scripts/analyze_stream.py 2500000 2437000000` | Throughput, true sample rate, noise floor, and DC prominence |
| **Testing** | Scroll Debounce Test| [`scripts/test_scroll_debounce.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_scroll_debounce.py) | `./scripts/test_scroll_debounce.py` | 50-hop frequency blast, continuity & RF noise stats check |
| **Testing** | Tune & Stream Test | [`scripts/test_tune_stream.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_tune_stream.py) | `./scripts/test_tune_stream.py` | Live channel hopping test during continuous streaming |
| **Testing** | Verify Raw Capture | [`scripts/verify_capture.py`](file:///home/benland100/Desktop/wifisdr/scripts/verify_capture.py) | `./scripts/verify_capture.py --file /tmp/stream.bin` | DMA packet headers (`0xA55A`), sequence, trailer check |
| **Testing** | Bus Pin Continuity | [`scripts/test_bus_wiring.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_bus_wiring.py) | `./scripts/test_bus_wiring.py` | GPIO-to-PL pin bit continuity verification |
| **OS / SD** | Populate SD Card | [`os/scripts/populate_sdcard.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/populate_sdcard.sh) | `./os/scripts/populate_sdcard.sh /media/$USER/BOOT /media/$USER/rootfs` | Populates FAT32 boot + ext4 rootfs partitions |
| **OS / SD** | Build Buildroot | [`os/scripts/build_buildroot.sh`](file:///home/benland100/Desktop/wifisdr/os/scripts/build_buildroot.sh) | `./os/scripts/build_buildroot.sh` | Mainline Buildroot kernel, U-Boot, and rootfs build |
| **Reference** | Full Tooling Guide | [`docs/SCRIPTS_AND_TOOLING.md`](file:///home/benland100/Desktop/wifisdr/docs/SCRIPTS_AND_TOOLING.md) | View in browser / IDE | Detailed descriptions, parameter flags, and architecture notes |

---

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
  - Remote headless flashing via MicroZed: `./esp32/flash.sh --remote 115200`
  - Local auto-detected port: `./esp32/flash.sh`
  - Specific port / baud: `./esp32/flash.sh /dev/ttyACM0 921600`
  - Flashes `bootloader.bin` at `0x0`, `partition-table.bin` at `0x8000`, and `wifisdr_esp32.bin` at `0x10000`.
* **Build Firmware**: Use [`esp32/build.sh`](file:///home/benland100/Desktop/wifisdr/esp32/build.sh).
  - Clean and rebuild: `./esp32/build.sh`
* **Run ESP-IDF Commands**: Use [`esp32/run_idf.sh`](file:///home/benland100/Desktop/wifisdr/esp32/run_idf.sh).
  - Monitor serial output: `./esp32/run_idf.sh idf.py -p /dev/ttyACM0 monitor`
  - Configuration menu: `./esp32/run_idf.sh idf.py menuconfig`

#### MicroZed Target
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
* **Wait for Boot / Network**: Use [`scripts/zed_wait.py`](file:///home/benland100/Desktop/wifisdr/scripts/zed_wait.py).
  - Wait for MicroZed to finish booting: `./scripts/zed_wait.py 192.168.1.217 60`

#### Host Software Compilation
* **Cross-Compile Host Binaries**: Use [`scripts/build_host.sh`](file:///home/benland100/Desktop/wifisdr/scripts/build_host.sh).
  - Standard build: `./scripts/build_host.sh`
  - Clean build: `./scripts/build_host.sh clean`
  - Compiles `wifisdr-ctl`, `wifisdr-capture`, `wifisdr-diag`, `rtl_tcp_server`, and `esp32_uart_bridge` to `host/bin/`.

#### Gateware Build & Simulation
* **Build Bitstream**: Use [`scripts/build_bitstream.sh`](file:///home/benland100/Desktop/wifisdr/scripts/build_bitstream.sh).
  - Synthesizes and implements design with timing closure, outputs `outputs/wifisdr.bit` and `outputs/wifisdr.xsa`.
* **Run Vivado Commands**: Use [`scripts/vivado.sh`](file:///home/benland100/Desktop/wifisdr/scripts/vivado.sh).
  - Run TCL script: `./scripts/vivado.sh -mode batch -source fpga/tcl/create_bd.tcl`
* **Run Simulations**:
  - Full pipeline: `./scripts/run_sim.sh`
  - Decimator module: `./scripts/sim_decim.sh`
* **Bus Deskew Calibration**: Use [`scripts/wifisdr_deskew.py`](file:///home/benland100/Desktop/wifisdr/scripts/wifisdr_deskew.py).
  - Sweeps MMCM sampling eye phase shift: `./scripts/wifisdr_deskew.py --ip 192.168.1.217`

#### End-to-End Testing & Verification
* **RTL-TCP Streaming Test**: Use [`scripts/test_rtltcp.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_rtltcp.py).
  - Test 1 MB capture: `./scripts/test_rtltcp.py -a 192.168.1.217 -p 1234 -b 1048576`
  - Custom frequency and rate: `./scripts/test_rtltcp.py -f 2412000000 -r 2500000`
* **Scroll Debounce & RF Noise Test**: Use [`scripts/test_scroll_debounce.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_scroll_debounce.py).
  - Test rapid frequency scrolling and Gaussian noise distribution: `./scripts/test_scroll_debounce.py`
* **Dynamic Tuning Continuity Test**: Use [`scripts/test_tune_stream.py`](file:///home/benland100/Desktop/wifisdr/scripts/test_tune_stream.py).
  - Test live channel switching while streaming: `./scripts/test_tune_stream.py`
* **Raw DMA Frame Validation**: Use [`scripts/verify_capture.py`](file:///home/benland100/Desktop/wifisdr/scripts/verify_capture.py).
  - Check frame sync, sequence monotonicity, and checksum: `./scripts/verify_capture.py --file /tmp/stream.bin`

