# WiFiSDR Helper Scripts & Tooling Reference

This document provides a comprehensive reference for all automation, build, flashing, execution, and verification scripts in the **WiFiSDR** repository.

---

## 1. General Invocation Invariant

> [!IMPORTANT]
> **Direct Execution Rule**:
> All scripts have executable permissions (`chmod +x`) and standard shebangs (`#!/usr/bin/env bash` or `#!/usr/bin/env python3`).
> **Always invoke scripts directly** (e.g. `./scripts/zed_run.py ...`, `./esp32/flash.sh ...`).
> **Never invoke scripts through interpreter prefixes** (do NOT use `python3 ./...`, `python ./...`, `bash ./...`, or `sh ./...`).

---

## 2. Target Execution & MicroZed Control (`scripts/`)

| Script | Purpose | Transport / Mechanism | Example Invocation |
|---|---|---|---|
| [`scripts/zed_run.py`](../scripts/zed_run.py) | Run command on MicroZed | SSH (`192.168.1.217`) with auto-fallback to Serial (`/dev/ttyUSB0`) | `./scripts/zed_run.py wifisdr-ctl --status`<br>`./scripts/zed_run.py "ps aux \| grep rtl"` |
| [`scripts/zed_ssh.sh`](../scripts/zed_ssh.sh) | Interactive terminal shell | SSH with Dropbear legacy crypto support (`-oHostKeyAlgorithms=+ssh-rsa`) | `./scripts/zed_ssh.sh`<br>`./scripts/zed_ssh.sh "wifisdr-ctl --status"` |
| [`scripts/zed_cp.py`](../scripts/zed_cp.py) | Send / fetch remote files | SCP with auto-fallback to chunked serial base64 transfer with MD5 | `./scripts/zed_cp.py host/bin/wifisdr-ctl :/usr/bin/wifisdr-ctl`<br>`./scripts/zed_cp.py :/tmp/capture.bin ./scratch/capture.bin` |
| [`scripts/zed_scp.sh`](../scripts/zed_scp.sh) | Fast network SCP | Legacy SCP (`-O`) with automated password handling | `./scripts/zed_scp.sh outputs/wifisdr.bit :/mnt/boot/wifisdr.bit` |
| [`scripts/zed_flash_bitstream.sh`](../scripts/zed_flash_bitstream.sh) | Deploy PL bitstream | Copies bitstream to `/mnt/boot` & `/lib/firmware`, reloads FPGA manager | `./scripts/zed_flash_bitstream.sh`<br>`./scripts/zed_flash_bitstream.sh --reboot` |
| [`scripts/zed_wait.py`](../scripts/zed_wait.py) | Wait for target to boot | Polls IP (`192.168.1.217` or arg) and SSH port 22 until responsive | `./scripts/zed_wait.py 192.168.1.217 60` |

### Key Details & Options
- **`zed_run.py`**:
  - Automatically handles SSH authentication (`root` / `root`) or serial login (`root` prompt).
  - Preserves command exit status and streams stdout/stderr.
- **`zed_cp.py`**:
  - Prefixed with `:` indicates the remote path on MicroZed.
  - When network is down, transfers file via serial console in 4 KiB base64 blocks verified against MD5 checksums.
- **`zed_flash_bitstream.sh`**:
  - Automatically loads the bitstream into `/mnt/boot/wifisdr.bit` (which U-Boot loads on cold boots) and triggers `/sys/class/fpga_manager/fpga0/firmware` for immediate PL reconfiguration.

---

## 3. ESP32-S3 Firmware Development, Control & Flashing

| Script | Purpose | Transport / Environment | Example Invocation |
|---|---|---|---|
| [`esp32/flash.sh`](../esp32/flash.sh)<br>(alias: [`scripts/esp_flash.sh`](../scripts/esp_flash.sh)) | Flash ESP32 firmware | Local USB CDC (`/dev/ttyACM0`) or Remote TCP Bridge (`--remote`) | `./esp32/flash.sh`<br>`./esp32/flash.sh --remote 115200`<br>`./esp32/flash.sh /dev/ttyACM0 921600` |
| [`scripts/esp_ctl.py`](../scripts/esp_ctl.py) | Interactive ESP32 control | Local USB CDC or MicroZed TCP bridge (`socket://192.168.1.217:5000`) | `./scripts/esp_ctl.py ping`<br>`./scripts/esp_ctl.py status`<br>`./scripts/esp_ctl.py start`<br>`./scripts/esp_ctl.py stop`<br>`./scripts/esp_ctl.py freq 2412000000`<br>`./scripts/esp_ctl.py gain 48`<br>`./scripts/esp_ctl.py raw "SET_PINS 0x1234"` |
| [`esp32/build.sh`](../esp32/build.sh) | Build ESP32 firmware | ESP-IDF environment | `./esp32/build.sh` |
| [`esp32/run_idf.sh`](../esp32/run_idf.sh) | Run ESP-IDF commands | Automatic environment export | `./esp32/run_idf.sh idf.py menuconfig`<br>`./esp32/run_idf.sh idf.py monitor` |

### Key Details & Options
- **`esp32/flash.sh --remote [baud]`**:
  - Uses MicroZed PL BOOT line (pin `V13`) and reset line (pin `U13`) via `wifisdr-ctl --esp-bootloader` to place the ESP32 into ROM bootloader mode headlessly over the network.
  - Connects `esptool.py` to `socket://192.168.1.217:5000` (`esp32_uart_bridge`) to write `bootloader.bin` (0x0), `partition-table.bin` (0x8000), and `wifisdr_esp32.bin` (0x10000), then automatically pulses hardware reset to restart the firmware.
- **`scripts/esp_ctl.py`**:
  - Sends line-buffered ASCII commands over serial or TCP socket and formats JSON/human-readable replies.

---

## 4. Host Software Compilation (`scripts/`)

| Script | Purpose | Toolchain / Output | Example Invocation |
|---|---|---|---|
| [`scripts/build_host.sh`](../scripts/build_host.sh) | Cross-compile host tools | Buildroot ARM GCC (`arm-linux-gcc`) $\rightarrow$ `host/bin/` | `./scripts/build_host.sh`<br>`./scripts/build_host.sh clean` |
| `wifisdr-rf-test` | Radio RF verification test suite | Standalone CLI tool on MicroZed verifying bus framing, RF PLL lock, gain response, and live noise | `./scripts/zed_run.py wifisdr-rf-test` |

### Key Details & Options
- **`build_host.sh`**:
  - Autodetects the cross-compiler in `build/buildroot/output/host/bin/arm-linux-gcc` or system `arm-linux-gnueabihf-gcc`.
  - Compiles: `wifisdr-ctl`, `wifisdr-capture`, `wifisdr-diag`, `wifisdr-rf-test`, `rtl_tcp_server`, and `esp32_uart_bridge`.
- **`wifisdr-rf-test`**:
  - Standalone verification tool executing all 4 radio diagnostic stages:
    1. **Physical Bus & Framing Test**: Verifies 0 framing errors across 50 SIMD ramp frames over the 16-bit parallel bus.
    2. **Synthesizer Sweep Test**: Verifies PLL lock and capacitor window length $\ge 8$ across 1900 MHz (5/6 mode), 2412, 2437, 2462, 2484 MHz.
    3. **Gain Response Test**: Sweeps gain codes 10..55, verifying monotonic gain staging and RMS power scaling.
    4. **Live RF Noise Test**: Captures 20 frames at 2.5 MSPS, verifying healthy Gaussian noise variance and negligible sample repeats ($< 0.1\%$).

---

## 5. Gateware Synthesis, Implementation & Simulation (`scripts/`)

| Script | Purpose | Tool / Output | Example Invocation |
|---|---|---|---|
| [`scripts/build_bitstream.sh`](../scripts/build_bitstream.sh) | Headless Vivado build | Vivado 2026.1 batch $\rightarrow$ `outputs/wifisdr.bit`, `outputs/wifisdr.xsa` | `./scripts/build_bitstream.sh` |
| [`scripts/vivado.sh`](../scripts/vivado.sh) | Vivado command wrapper | Sets environment and runs Vivado | `./scripts/vivado.sh -mode batch -source fpga/tcl/build_bitstream.tcl`<br>`./scripts/vivado.sh -mode tcl` |
| [`scripts/run_sim.sh`](../scripts/run_sim.sh) | Full datapath testbench | Vivado XSim $\rightarrow$ simulation log | `./scripts/run_sim.sh` |
| [`scripts/sim_decim.sh`](../scripts/sim_decim.sh) | Decimator testbench | Vivado XSim $\rightarrow$ decimator log | `./scripts/sim_decim.sh` |
| [`scripts/wifisdr_deskew.py`](../scripts/wifisdr_deskew.py) | Dynamic phase calibration | Sweeps MMCM PSEN steps across 360 degrees | `./scripts/wifisdr_deskew.py --ip 192.168.1.217` |

### Key Details & Options
- **`build_bitstream.sh`**:
  - Calls `vivado.sh -mode batch -source fpga/tcl/build_bitstream.tcl`.
  - Runs synthesis, opt_design, place_design, phys_opt_design, route_design, and write_bitstream.
  - Reports timing slack (WNS/WHS) and copies artifacts to `outputs/`.
- **`run_sim.sh` & `sim_decim.sh`**:
  - Compiles RTL sources with `xvlog` and runs `xelab` / `xsim` in headless batch mode.
- **`wifisdr_deskew.py`**:
  - Commands the PL MMCM phase-shift controller (`wifisdr_ctrl_axi.v` reg `0x20`) across all 1,120 fine phase steps, inspecting link framing errors (`0x18`) and reorder discards (`0x14`) to identify the center of the sampling eye.

---

## 6. End-to-End Radio & Streaming Verification Tests (`scripts/`)

| Script | Purpose | Validated Criteria | Example Invocation |
|---|---|---|---|
| [`scripts/test_rtltcp.py`](../scripts/test_rtltcp.py) | RTL-TCP streaming client | Handshake (`RTL0`), frequency tuning, rate configuration, and sample throughput | `./scripts/test_rtltcp.py -a 192.168.1.217 -p 1234 -b 1048576`<br>`./scripts/test_rtltcp.py -f 2412000000 -r 2500000` |
| [`scripts/analyze_stream.py`](../scripts/analyze_stream.py) | Stream & spectral analyzer | Measures actual MB/s, MSPS, RF noise floor, DC carrier prominence, and filter cutoffs | `./scripts/analyze_stream.py 2500000 2437000000` |
| [`scripts/test_scroll_debounce.py`](../scripts/test_scroll_debounce.py) | Rapid scroll stress test | Blasts 50 tuning commands in ~200 ms, verifies stream continuity & live RF Gaussian noise | `./scripts/test_scroll_debounce.py` |
| [`scripts/test_tune_stream.py`](../scripts/test_tune_stream.py) | Dynamic retuning test | Hops frequency across 2412, 2437, 2462, 2484 MHz during active stream | `./scripts/test_tune_stream.py` |
| [`scripts/verify_capture.py`](../scripts/verify_capture.py) | Raw DMA frame validator | Checks `0xA55A` frame sync, sequential sequence IDs, and `0x55AA55AA` trailer | `./scripts/verify_capture.py --file /tmp/capture.bin` |
| [`scripts/test_bus_wiring.py`](../scripts/test_bus_wiring.py) | Hardware bus continuity | Sends bit patterns on ESP32 GPIOs and verifies PL pin capture | `./scripts/test_bus_wiring.py` |

---

## 7. OS, Kernel & MicroSD Card Deployment (`os/scripts/`)

| Script | Purpose | Operating System Scope | Example Invocation |
|---|---|---|---|
| [`os/scripts/build_buildroot.sh`](../os/scripts/build_buildroot.sh) | Build Linux OS from source | Clones and compiles mainline Buildroot for MicroZed (`uImage`, `u-boot.elf`, `rootfs.tar`) | `./os/scripts/build_buildroot.sh` |
| [`os/scripts/populate_sdcard.sh`](../os/scripts/populate_sdcard.sh) | Populate MicroSD partitions | Formats/copies files to FAT32 boot partition and ext4 rootfs partition | `./os/scripts/populate_sdcard.sh /media/$USER/BOOT /media/$USER/rootfs` |
| [`os/scripts/package_bootbin.sh`](../os/scripts/package_bootbin.sh) | Package Xilinx `BOOT.BIN` | Combines FSBL, bitstream, and U-Boot with Bootgen | `./os/scripts/package_bootbin.sh` |
| [`os/scripts/build_sdcard.sh`](../os/scripts/build_sdcard.sh) | Stage SD card staging dir | Prepares boot assets in `build/sdcard/` | `./os/scripts/build_sdcard.sh` |
| [`os/scripts/init_wifisdr.sh`](../os/scripts/init_wifisdr.sh) | MicroZed target boot daemon | Installed to `/etc/init.d/S90wifisdr` on target rootfs | Executed automatically on target boot |
