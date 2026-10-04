#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v idf.py &>/dev/null; then
    if [[ -f /usr/share/esp-idf/export.sh ]]; then
        source /usr/share/esp-idf/export.sh
    else
        echo "[-] Error: idf.py not on PATH and /usr/share/esp-idf/export.sh not found." >&2
        exit 1
    fi
fi

CMD="${1:-build}"
if [[ $# -gt 0 ]]; then
    shift
fi

cd "${SCRIPT_DIR}"
idf.py "${CMD}" "$@"
