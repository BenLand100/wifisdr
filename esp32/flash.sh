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

IS_REMOTE=0
REMOTE_HOST="${WIFISDR_IP:-192.168.1.215}"
REMOTE_PORT="5000"
TARGET_PORT="${1:-}"
BAUD_RATE="${2:-921600}"
BIN_PATH="${3:-${REPO_ROOT}/esp32/build/wifisdr_esp32.bin}"

if [[ "${TARGET_PORT}" == "--remote" || "${TARGET_PORT}" == "-r" ]]; then
    IS_REMOTE=1
    TARGET_PORT="socket://${REMOTE_HOST}:${REMOTE_PORT}"
    BAUD_RATE="${2:-921600}"
    BIN_PATH="${3:-${REPO_ROOT}/esp32/build/wifisdr_esp32.bin}"
elif [[ "${TARGET_PORT}" =~ ^socket:// ]]; then
    IS_REMOTE=1
fi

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
if [[ "${NO_BUILD:-0}" != "1" ]]; then
    echo "[*] Building firmware via Makefile..."
    make -C "${REPO_ROOT}/esp32"
elif [[ ! -f "${BIN_PATH}" ]]; then
    echo "[-] Error: Firmware binary not present and NO_BUILD=1." >&2
    exit 1
fi

# 3. Detect serial port if not provided
if [[ -z "${TARGET_PORT}" ]]; then
    echo "[*] Auto-detecting ESP32-S3 serial port..."
    DETECTED_PORTS=( $(ls /dev/ttyACM* /dev/ttyUSB* 2>/dev/null || true) )

    if [[ ${#DETECTED_PORTS[@]} -eq 0 ]]; then
        echo "[*] No local USB serial ports found (/dev/ttyACM* or /dev/ttyUSB*)."
        echo "[*] Falling back to remote MicroZed socket bridge: socket://${REMOTE_HOST}:${REMOTE_PORT}"
        IS_REMOTE=1
        TARGET_PORT="socket://${REMOTE_HOST}:${REMOTE_PORT}"
    elif [[ ${#DETECTED_PORTS[@]} -eq 1 ]]; then
        TARGET_PORT="${DETECTED_PORTS[0]}"
        echo "[+] Found single serial port: ${TARGET_PORT}"
    else
        echo "[!] Multiple serial ports found: ${DETECTED_PORTS[*]}"
        TARGET_PORT="${DETECTED_PORTS[0]}"
        echo "[*] Defaulting to: ${TARGET_PORT} (pass port as 1st argument to override)"
    fi
fi

if [[ "${IS_REMOTE}" -eq 1 ]]; then
    echo "[*] Remote flashing enabled over MicroZed TCP bridge: ${TARGET_PORT}"
    echo "[*] Ensuring ESP32 enters ROM bootloader and bridge is listening on MicroZed..."
    "${REPO_ROOT}/scripts/zed_run.py" "kill -9 \$(pidof rtl_tcp_server esp32_uart_bridge) 2>/dev/null || true; wifisdr-ctl --esp-bootloader && /usr/bin/esp32_uart_bridge -p ${REMOTE_PORT} -d /dev/ttyPS1 -b ${BAUD_RATE} & sleep 1; pidof esp32_uart_bridge"
fi

echo "[*] Flashing ESP32-S3 on port: ${TARGET_PORT} at ${BAUD_RATE} baud"
echo "[*] Binary: ${BIN_PATH} ($(stat -c%s "${BIN_PATH}") bytes)"

# 4. Check permissions on serial port
if [[ "${IS_REMOTE}" -eq 0 && ! -w "${TARGET_PORT}" ]]; then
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

if [[ "${IS_REMOTE}" -eq 1 ]]; then
    echo "[*] Rebooting ESP32 into application firmware and restarting rtl_tcp_server..."
    "${REPO_ROOT}/scripts/zed_run.py" "kill -9 \$(pidof esp32_uart_bridge) 2>/dev/null || true; wifisdr-ctl --esp-reset && sleep 1 && /etc/init.d/S90wifisdr restart"
fi

echo "=============================================================================="
echo "[+] ESP32-S3 Firmware Flash Complete!"
echo "[+] The ESP32 is now running the WiFiSDR dual-core bare-metal firmware."
echo "[*] Startup State: STANDBY (awaiting 'START' command over UART or MicroZed host)"
echo "[*] Forwarded Clock: GPIO 41 (20 MHz) will begin output on link start."
echo "=============================================================================="
