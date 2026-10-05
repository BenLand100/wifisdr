#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Load local configuration
if [[ -f "${ROOT_DIR}/config.env" ]]; then
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/config.env"
fi

VIVADO_BIN="${VIVADO_BIN:-/opt/vivado/2026.1/Vivado/bin/vivado}"

if [[ ! -x "${VIVADO_BIN}" ]]; then
    echo "ERROR: Vivado executable not found at: ${VIVADO_BIN}" >&2
    echo "Please update VIVADO_BIN in config.env" >&2
    exit 1
fi

echo "=== Building WiFiSDR Bitstream using Vivado: ${VIVADO_BIN} ==="
cd "${ROOT_DIR}"
exec "${VIVADO_BIN}" -mode batch -notrace -source "${ROOT_DIR}/fpga/tcl/build_bitstream.tcl"
