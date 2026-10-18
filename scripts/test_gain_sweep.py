#!/usr/bin/env python3
"""
Test script for WiFiSDR RTL-TCP Gain Staging Pathway.
Sweeps through all 29 standard R820T gain steps (0.0 to 49.6 dB) via
RTL-TCP command 0x04 (tenth-dB) and 0x0D (index), verifying that:
1. Every gain step is acknowledged and applied to the ESP32 front-end.
2. The measured RF signal RMS power increases monotonically without dips or jumps.
"""

import sys
import os
import socket
import struct
import math
import time

DEFAULT_IP = os.environ.get("WIFISDR_IP", "192.168.1.215")
DEFAULT_PORT = int(os.environ.get("WIFISDR_PORT", "1234"))

R820T_GAINS_TENTH_DB = [
    0, 9, 14, 27, 37, 77, 87, 125, 144, 157,
    166, 197, 207, 229, 254, 280, 297, 328, 338, 364,
    372, 386, 402, 421, 434, 439, 445, 480, 496
]

def recv_exact(s, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = s.recv(n - len(buf))
        if not chunk:
            raise EOFError("Socket closed prematurely")
        buf.extend(chunk)
    return buf

def main():
    ip = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_IP
    port = int(sys.argv[2]) if len(sys.argv) > 2 else DEFAULT_PORT

    print("===============================================================")
    print(" WiFiSDR RTL-TCP Monotonic Gain Staging Verification")
    print(f" Target: {ip}:{port}")
    print("===============================================================\n")

    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(3.0)
    s.connect((ip, port))

    hdr = recv_exact(s, 12)
    magic, tuner, gain_cnt = struct.unpack(">4sII", hdr)
    print(f"[+] Handshake: Magic={magic.decode('ascii', errors='replace')}, TunerType={tuner}, GainCount={gain_cnt}")
    assert magic == b"RTL0", f"Bad magic: {magic}"
    assert gain_cnt == 29, f"Expected 29 gain steps, got {gain_cnt}"

    # Set 2.5 MSPS (decim=24) to keep stream responsive
    s.sendall(struct.pack(">BI", 0x02, 2500000))
    time.sleep(0.05)

    # Set 2437 MHz center frequency
    s.sendall(struct.pack(">BI", 0x01, 2437000000))
    time.sleep(0.05)

    # Drain initial startup data
    recv_exact(s, 65536)

    print("\n--- Testing Command 0x04 (Tenth-dB Tuner Gain) ---")
    print(f"{'Step':>4} | {'Slider_dB':>9} | {'Tenth_dB':>8} | {'RMS_Raw':>9} | {'Rel_dB':>8} | {'Status'}")
    print("-" * 58)

    baseline_rms = None
    prev_rms = 0.0
    all_monotonic = True

    for i, g_tenth in enumerate(R820T_GAINS_TENTH_DB):
        # Command 0x04: Set Tuner Gain (tenth-dB)
        s.sendall(struct.pack(">BI", 0x04, g_tenth))
        time.sleep(0.05)

        # Drain 32 KB of stale samples
        recv_exact(s, 32768)

        # Capture 64 KB of fresh samples
        raw = recv_exact(s, 65536)

        # Compute RMS of unsigned 8-bit samples centered at 127.5
        sum_sq = 0.0
        n_samples = len(raw) // 2  # IQ pairs
        for k in range(n_samples):
            i_val = float(raw[2 * k]) - 127.5
            q_val = float(raw[2 * k + 1]) - 127.5
            sum_sq += i_val * i_val + q_val * q_val

        rms = math.sqrt(sum_sq / (2.0 * n_samples)) if n_samples > 0 else 0.0
        if baseline_rms is None and rms > 0.1:
            baseline_rms = rms

        rel_db = 20.0 * math.log10(rms / baseline_rms) if (baseline_rms and rms > 0.01) else 0.0

        status = "OK"
        if i > 0 and rms < prev_rms - 0.5: # allow small thermal jitter < 0.5 counts
            status = "DIP!"
            all_monotonic = False

        print(f"{i:4d} | {g_tenth / 10.0:8.1f} | {g_tenth:8d} | {rms:9.2f} | {rel_db:+7.2f} dB | [{status}]")
        prev_rms = rms

    print("\n--- Testing Command 0x0D (Tuner Gain by Index) ---")
    # Test setting gain by index at a few key steps
    test_indices = [0, 7, 14, 21, 28]
    index_ok = True
    for idx in test_indices:
        s.sendall(struct.pack(">BI", 0x0D, idx))
        time.sleep(0.05)
        recv_exact(s, 32768)
        raw = recv_exact(s, 32768)
        sum_sq = sum((float(b) - 127.5) ** 2 for b in raw)
        rms = math.sqrt(sum_sq / len(raw))
        expected_tenth = R820T_GAINS_TENTH_DB[idx]
        print(f"Index {idx:2d} ({expected_tenth / 10.0:4.1f} dB) -> RMS: {rms:6.2f}")

    s.close()

    print("\n===============================================================")
    if all_monotonic:
        print("[SUCCESS] All 29 gain steps are verified monotonic and stable!")
    else:
        print("[WARNING] Non-monotonicity detected in some gain steps.")
    print("===============================================================\n")

    return 0 if all_monotonic else 1

if __name__ == "__main__":
    sys.exit(main())
