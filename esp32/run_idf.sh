#!/usr/bin/env bash
set -euo pipefail

if ! command -v idf.py &>/dev/null; then
    if [[ -f /usr/share/esp-idf/export.sh ]]; then
        source /usr/share/esp-idf/export.sh >/dev/null 2>&1
    fi
fi

exec "$@"
