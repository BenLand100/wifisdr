#!/usr/bin/env python3
"""
WiFiSDR Physical Bus Wire & Pin Diagnostic Suite
Tests static bit patterns across all 16 data lines between ESP32 and MicroZed.
"""

import sys
import time
import subprocess

import re

def send_esp_cmd(cmd):
    # Try local USB serial first if available
    try:
        res = subprocess.run(["./scripts/esp_ctl.py", "raw", cmd],
                             capture_output=True, text=True, timeout=1.0)
        if res.returncode == 0 and res.stdout.strip():
            return res.stdout.strip()
    except Exception:
        pass
    # Fallback to MicroZed UART link (/dev/ttyPS1) via zed_run.py
    res = subprocess.run(["./scripts/zed_run.py", f"wifisdr-ctl --esp-cmd '{cmd}'"],
                         capture_output=True, text=True, timeout=5.0)
    return res.stdout.strip()

def read_zed_pins():
    res = subprocess.run(["./scripts/zed_run.py", "wifisdr-ctl -P"],
                         capture_output=True, text=True, timeout=10.0)
    out = res.stdout
    # Looking for: [WiFiSDR] Physical Pins (0x10): 0xXXXX
    m = re.search(r"Physical Pins \(0x10\):\s+0x([0-9A-Fa-f]{4})", out)
    if m:
        return int(m.group(1), 16)
    return None

def main():
    print("=======================================================")
    print(" WiFiSDR 16-Bit Physical Bus Hardware Diagnostics")
    print("=======================================================")

    # 1. Ping ESP32
    ping = send_esp_cmd("PING")
    if "PONG" not in ping:
        print("[-] Error: ESP32 not responding to PING!")
        sys.exit(1)
    print("[+] ESP32 Serial Link: ACTIVE")

    # 2. Test All Zeros
    send_esp_cmd("SET_PINS 0x0000")
    time.sleep(0.05)
    pins = read_zed_pins()
    if pins is None:
        print("[-] Error: Could not read pins from MicroZed!")
        sys.exit(1)
    print(f"[*] Base Level Test (All Low): 0x{pins:04X} {'[PASS]' if pins == 0 else '[FAIL - Stuck High]'}")

    # 3. Test All Ones
    send_esp_cmd("SET_PINS 0xFFFF")
    time.sleep(0.05)
    pins = read_zed_pins()
    if pins is None:
        print("[-] Error: Could not read pins from MicroZed!")
        sys.exit(1)
    print(f"[*] Rail Level Test (All High): 0x{pins:04X} {'[PASS]' if pins == 0xFFFF else '[FAIL - Stuck Low]'}")

    # 4. Walking 1s across all 16 pins
    print("\n--- Walking 1s Pin Continuity & Mapping Check ---")
    errors = 0
    lane_names = [
        "Lane 0 Bit 0 (GPIO 4  -> T11)",
        "Lane 0 Bit 1 (GPIO 5  -> T10)",
        "Lane 0 Bit 2 (GPIO 6  -> T12)",
        "Lane 0 Bit 3 (GPIO 7  -> U12)",
        "Lane 0 Bit 4 (GPIO 15 -> V12)",
        "Lane 0 Bit 5 (GPIO 16 -> W13)",
        "Lane 0 Bit 6 (GPIO 17 -> T14)",
        "Lane 0 Bit 7 (GPIO 18 -> T15)",
        "Lane 1 Bit 0 (GPIO 3  -> P14)",
        "Lane 1 Bit 1 (GPIO 46 -> R14)",
        "Lane 1 Bit 2 (GPIO 9  -> Y16)",
        "Lane 1 Bit 3 (GPIO 10 -> Y17)",
        "Lane 1 Bit 4 (GPIO 11 -> W14)",
        "Lane 1 Bit 5 (GPIO 12 -> Y14)",
        "Lane 1 Bit 6 (GPIO 13 -> V15)",
        "Lane 1 Bit 7 (GPIO 14 -> W15)",
    ]

    for bit in range(16):
        expected = 1 << bit
        send_esp_cmd(f"SET_PINS 0x{expected:04X}")
        time.sleep(0.05)
        actual = read_zed_pins()
        
        status = "[PASS]"
        if actual != expected:
            act_str = f"0x{actual:04X}" if actual is not None else "None"
            status = f"[FAIL - got {act_str}]"
            errors += 1
        
        act_display = f"0x{actual:04X}" if actual is not None else "None  "
        print(f"  Bit {bit:2d} | Expected: 0x{expected:04X} | Read: {act_display} | {status} | {lane_names[bit]}")

    print("\n=======================================================")
    if errors == 0:
        print("[+] 16-BIT PHYSICAL BUS INTEGRITY: 100% VERIFIED!")
        print("    All 16 GPIO lines are properly connected with zero shorts or open circuits.")
    else:
        print(f"[-] DETECTED {errors} BUS PIN ERRORS! Check physical wiring table.")
    print("=======================================================")

    # Reset pins to 0
    send_esp_cmd("SET_PINS 0x0000")

if __name__ == "__main__":
    main()
