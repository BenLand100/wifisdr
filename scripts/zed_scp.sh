#!/usr/bin/env bash
# ==============================================================================
# WiFiSDR MicroZed Secure Copy (SCP) Helper Script
# ==============================================================================
# Copies files to and from the MicroZed target over SSH/SCP.
# Automatically supplies Dropbear-compatible options (-O, weak crypto bypass)
# and expands leading ':' arguments to 'root@<TARGET_IP>:'.
#
# Usage:
#   ./scripts/zed_scp.sh [SCP_OPTIONS] <SOURCE> <DESTINATION>
#
# Examples:
#   # Send FPGA bitstream to MicroZed boot partition:
#   ./scripts/zed_scp.sh outputs/wifisdr.bit :/mnt/boot/wifisdr.bit
#
#   # Send host binary to MicroZed:
#   ./scripts/zed_scp.sh host/bin/wifisdr-ctl :/usr/bin/wifisdr-ctl
#
#   # Retrieve raw capture from MicroZed to local directory:
#   ./scripts/zed_scp.sh :/tmp/stream.raw ./scratch/stream.raw
#
#   # Recursively copy a directory:
#   ./scripts/zed_scp.sh -r host/bin/ :/tmp/host_bin/
# ==============================================================================

set -euo pipefail

TARGET_IP="${WIFISDR_IP:-192.168.1.215}"
TARGET_USER="root"
TARGET_PASS="root"

SCP_OPTS=(
    -F /dev/null
    -O
    -o "IgnoreUnknown=WarnWeakCrypto"
    -o "WarnWeakCrypto=no"
    -o "StrictHostKeyChecking=no"
    -o "UserKnownHostsFile=/dev/null"
    -o "ConnectTimeout=5"
)

if [[ $# -eq 0 || "$1" == "-h" || "$1" == "--help" ]]; then
    grep '^#' "$0" | cut -c 3-
    exit 0
fi

# Expand any leading ':' prefix into 'root@<TARGET_IP>:'
ARGS=()
for arg in "$@"; do
    if [[ "$arg" == :* ]]; then
        ARGS+=("${TARGET_USER}@${TARGET_IP}:${arg:1}")
    else
        ARGS+=("$arg")
    fi
done

if command -v sshpass >/dev/null 2>&1; then
    exec sshpass -p "${TARGET_PASS}" scp "${SCP_OPTS[@]}" "${ARGS[@]}"
else
    exec scp "${SCP_OPTS[@]}" "${ARGS[@]}"
fi
