#!/usr/bin/env bash
# ==============================================================================
# WiFiSDR - ESP32-S3 Firmware Flashing Script
# ==============================================================================
# Usage:
#   ./esp32/flash.sh [PORT] [BAUD] [BIN_PATH]
# Examples:
#   ./esp32/flash.sh                     # Auto-detects port, default 921600 baud
#   ./esp32/flash.sh /dev/ttyUSB0        # Specific port
#   ./esp32/flash.sh /dev/ttyACM0 460800 # Custom baud
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TARGET_PORT="${1:-}"
BAUD_RATE="${2:-921600}"
BIN_PATH="${3:-${REPO_ROOT}/esp32/build/wifisdr_esp32.bin}"

# 1. Locate esptool
ESPTOOL_BIN=""
if command -v esptool.py &>/dev/null; then
    ESPTOOL_BIN="esptool.py"
elif command -v esptool &>/dev/null; then
    ESPTOOL_BIN="esptool"
else
    echo "[-] Error: Neither esptool.py nor esptool found on PATH." >&2
    echo "    Please install esptool via: pip install esptool" >&2
    exit 1
fi

echo "[*] Using ESP tool: ${ESPTOOL_BIN}"

# 2. Check or build binary
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "[*] Firmware binary not found at ${BIN_PATH}."
    echo "[*] Attempting to build via Makefile..."
    if command -v xtensa-esp32s3-elf-gcc &>/dev/null; then
        make -C "${REPO_ROOT}/esp32"
    else
        echo "[-] Error: Firmware binary not present and 'xtensa-esp32s3-elf-gcc' not found on PATH." >&2
        echo "    Provide a pre-built binary path: ./esp32/flash.sh <PORT> <BAUD> <PATH_TO_BIN>" >&2
        exit 1
    fi
fi

# 3. Detect serial port if not provided
if [[ -z "${TARGET_PORT}" ]]; then
    echo "[*] Auto-detecting ESP32-S3 serial port..."
    DETECTED_PORTS=( $(ls /dev/ttyACM* /dev/ttyUSB* 2>/dev/null || true) )

    if [[ ${#DETECTED_PORTS[@]} -eq 0 ]]; then
        echo "[-] Error: No serial ports (/dev/ttyACM* or /dev/ttyUSB*) detected." >&2
        echo "    Please plug in your ESP32-S3 development board or specify port manually:" >&2
        echo "    ./esp32/flash.sh /dev/ttyUSB0" >&2
        exit 1
    elif [[ ${#DETECTED_PORTS[@]} -eq 1 ]]; then
        TARGET_PORT="${DETECTED_PORTS[0]}"
        echo "[+] Found single serial port: ${TARGET_PORT}"
    else
        echo "[!] Multiple serial ports found: ${DETECTED_PORTS[*]}"
        TARGET_PORT="${DETECTED_PORTS[0]}"
        echo "[*] Defaulting to: ${TARGET_PORT} (pass port as 1st argument to override)"
    fi
fi

echo "[*] Flashing ESP32-S3 on port: ${TARGET_PORT} at ${BAUD_RATE} baud"
echo "[*] Binary: ${BIN_PATH} ($(stat -c%s "${BIN_PATH}") bytes)"

# 4. Check permissions on serial port
if [[ ! -w "${TARGET_PORT}" ]]; then
    echo "[!] Warning: User does not have write permissions to ${TARGET_PORT}."
    echo "[*] Attempting to invoke esptool with sudo..."
    SUDO_CMD="sudo"
else
    SUDO_CMD=""
fi

# 5. Execute Flash Programming
BUILD_DIR="${REPO_ROOT}/esp32/build"
if [[ -f "${BUILD_DIR}/bootloader/bootloader.bin" && -f "${BUILD_DIR}/partition_table/partition-table.bin" ]]; then
    ${SUDO_CMD} "${ESPTOOL_BIN}" \
        --chip esp32s3 \
        --port "${TARGET_PORT}" \
        --baud "${BAUD_RATE}" \
        --before default_reset \
        --after hard_reset \
        write_flash \
        --flash_mode dio \
        --flash_freq 80m \
        --flash_size detect \
        0x0 "${BUILD_DIR}/bootloader/bootloader.bin" \
        0x8000 "${BUILD_DIR}/partition_table/partition-table.bin" \
        0x10000 "${BIN_PATH}"
else
    ${SUDO_CMD} "${ESPTOOL_BIN}" \
        --chip esp32s3 \
        --port "${TARGET_PORT}" \
        --baud "${BAUD_RATE}" \
        --before default_reset \
        --after hard_reset \
        write_flash \
        --flash_mode dio \
        --flash_freq 80m \
        --flash_size detect \
        0x10000 "${BIN_PATH}"
fi

echo "=============================================================================="
echo "[+] ESP32-S3 Firmware Flash Complete!"
echo "[+] The ESP32 is now running the WiFiSDR dual-core bare-metal firmware."
echo "[*] Startup State: STANDBY (awaiting 'START' command over UART or MicroZed host)"
echo "[*] Forwarded Clock: GPIO 41 (20 MHz) will begin output on link start."
echo "=============================================================================="
