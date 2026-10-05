#!/usr/bin/env bash
# ==============================================================================
# WiFiSDR MicroZed Gateware Flashing & PL Programming Script
# ==============================================================================
# Deploys a compiled Vivado bitstream to the MicroZed SOM:
#   1. Copies bitstream to /mnt/boot/wifisdr.bit (persistent across reboots via U-Boot)
#   2. Copies bitstream to /lib/firmware/wifisdr.bit
#   3. Optionally reprograms the FPGA Programmable Logic (PL) live via sysfs fpga_manager
#
# Usage:
#   ./scripts/zed_flash_bitstream.sh [OPTIONS] [BITSTREAM_PATH]
#
# Options:
#   --load        (Default) Reprogram PL live via Linux FPGA manager after copying
#   --reboot      Reboot MicroZed to load bitstream via U-Boot
#   --no-load     Copy bitstream to /mnt/boot/wifisdr.bit only (no immediate reload)
#   -h, --help    Show this help message
#
# Examples:
#   ./scripts/zed_flash_bitstream.sh                     # Deploys outputs/wifisdr.bit & reloads PL
#   ./scripts/zed_flash_bitstream.sh --reboot            # Deploys outputs/wifisdr.bit & reboots
#   ./scripts/zed_flash_bitstream.sh path/to/custom.bit  # Deploys custom bitstream
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BIT_PATH="${REPO_ROOT}/outputs/wifisdr.bit"
ACTION="load"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --load)
            ACTION="load"
            shift
            ;;
        --reboot)
            ACTION="reboot"
            shift
            ;;
        --no-load)
            ACTION="no-load"
            shift
            ;;
        -h|--help)
            grep '^#' "$0" | cut -c 3-
            exit 0
            ;;
        *)
            BIT_PATH="$1"
            shift
            ;;
    esac
done

if [[ ! -f "${BIT_PATH}" ]]; then
    echo "[-] Error: Bitstream not found at ${BIT_PATH}." >&2
    echo "    Build it first via: vivado -mode batch -source fpga/tcl/build_bitstream.tcl" >&2
    exit 1
fi

BIT_SIZE=$(stat -c%s "${BIT_PATH}")
echo "[*] WiFiSDR MicroZed Bitstream Flasher"
echo "[*] Bitstream: ${BIT_PATH} (${BIT_SIZE} bytes)"

# Step 1: Copy bitstream to MicroZed /mnt/boot and /lib/firmware
echo "[1/3] Uploading bitstream to MicroZed..."
"${SCRIPT_DIR}/zed_scp.sh" "${BIT_PATH}" ":/mnt/boot/wifisdr.bit"

# Step 2: Ensure /lib/firmware exists and sync copy
echo "[2/3] Updating /lib/firmware/wifisdr.bit..."
"${SCRIPT_DIR}/zed_run.py" "mkdir -p /lib/firmware && cp /mnt/boot/wifisdr.bit /lib/firmware/wifisdr.bit && sync"

# Step 3: Action (load, reboot, or done)
if [[ "${ACTION}" == "load" ]]; then
    echo "[3/3] Programming FPGA PL live via Linux FPGA manager..."
    "${SCRIPT_DIR}/zed_run.py" "echo wifisdr.bit > /sys/class/fpga_manager/fpga0/firmware"
    STATE=$("${SCRIPT_DIR}/zed_run.py" "cat /sys/class/fpga_manager/fpga0/state" 2>/dev/null || echo "unknown")
    echo "[+] FPGA State: ${STATE}"
    if [[ "${STATE}" =~ "operating" ]]; then
        echo "[+] Gateware programming succeeded!"
    else
        echo "[!] Notice: FPGA State is '${STATE}'. Checking hardware status..."
    fi
    "${SCRIPT_DIR}/zed_run.py" "wifisdr-ctl --status" || true
elif [[ "${ACTION}" == "reboot" ]]; then
    echo "[3/3] Rebooting MicroZed to apply bitstream via U-Boot..."
    "${SCRIPT_DIR}/zed_run.py" "reboot" || true
    echo "[+] Reboot initiated. MicroZed will reload gateware from /mnt/boot/wifisdr.bit."
else
    echo "[3/3] Bitstream staged in /mnt/boot/wifisdr.bit. Will take effect on next boot."
fi

echo "[+] Done."
