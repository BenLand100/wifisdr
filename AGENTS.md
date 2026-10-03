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
