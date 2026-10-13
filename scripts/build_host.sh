#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TOOLCHAIN_BIN="${REPO_ROOT}/build/buildroot/output/host/bin"

if [[ -x "${TOOLCHAIN_BIN}/arm-linux-gcc" ]]; then
    CC="${TOOLCHAIN_BIN}/arm-linux-gcc"
elif [[ -x "${TOOLCHAIN_BIN}/arm-buildroot-linux-gnueabihf-gcc" ]]; then
    CC="${TOOLCHAIN_BIN}/arm-buildroot-linux-gnueabihf-gcc"
elif command -v arm-linux-gnueabihf-gcc &>/dev/null; then
    CC="arm-linux-gnueabihf-gcc"
else
    echo "[-] Error: ARM cross compiler not found in ${TOOLCHAIN_BIN} or PATH." >&2
    exit 1
fi

echo "[*] Using ARM cross compiler: ${CC}"
make -C "${REPO_ROOT}/host" CC="${CC}" "$@"
