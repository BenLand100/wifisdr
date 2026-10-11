#!/usr/bin/env bash
# ==============================================================================
# Helper script to invoke Vivado with environment properly set
# ==============================================================================
set -euo pipefail

VIVADO_SETTINGS="/opt/vivado/2026.1/Vivado/settings64.sh"
if [[ ! -f "$VIVADO_SETTINGS" ]]; then
    echo "ERROR: Vivado settings not found at $VIVADO_SETTINGS" >&2
    exit 1
fi

source "$VIVADO_SETTINGS"
exec vivado "$@"
