#!/bin/bash
# Connect to WiFiSDR MicroZed via SSH with WarnWeakCrypto disabled
TARGET_IP="${WIFISDR_IP:-192.168.1.215}"

SSH_OPTS=(
    -F /dev/null
    -o "IgnoreUnknown=WarnWeakCrypto"
    -o "WarnWeakCrypto=no"
    -o "StrictHostKeyChecking=no"
    -o "UserKnownHostsFile=/dev/null"
)

if command -v sshpass >/dev/null 2>&1; then
    exec sshpass -p root ssh "${SSH_OPTS[@]}" "root@$TARGET_IP" "$@"
else
    exec ssh "${SSH_OPTS[@]}" "root@$TARGET_IP" "$@"
fi
