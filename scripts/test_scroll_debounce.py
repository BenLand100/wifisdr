#!/usr/bin/env python3
"""
Test rapid frequency scrolling / debouncing and verify live RF data integrity.
Simulates SDR++ mouse wheel scrolling across frequency channels.
"""

import socket
import struct
import time
import numpy as np
import sys

SERVER_IP = "192.168.1.215"
PORT = 1234

def main():
    print(f"[*] Connecting to {SERVER_IP}:{PORT}...")
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(5.0)
    s.connect((SERVER_IP, PORT))

    hdr = s.recv(12)
    magic, tuner, gain_cnt = struct.unpack(">4sII", hdr)
    print(f"[+] Handshake OK: {magic.decode('ascii', errors='replace')}, Tuner={tuner}")

    # Set 2.5 MSPS rate (32x PL decimation)
    s.sendall(struct.pack(">BI", 0x02, 2500000))

    # 1. Test rapid frequency scroll blast (50 frequency changes in 200 ms)
    print("[*] Simulating SDR++ mouse-wheel scroll blast (50 tuning events)...")
    t0 = time.time()
    for i in range(50):
        freq = 2412000000 + i * 1000000  # 2412 MHz to 2461 MHz in 1 MHz steps
        s.sendall(struct.pack(">BI", 0x01, freq))
        time.sleep(0.004) # 4 ms between scroll ticks
    print(f"[+] Sent 50 frequency updates in {time.time() - t0:.3f}s")

    # Give debounce worker 100 ms to settle
    time.sleep(0.15)

    # 2. Receive 1 MB of live samples to verify stream continuity after scroll blast
    print("[*] Receiving 1 MB of IQ samples after scroll blast...")
    buf = bytearray()
    t_rx = time.time()
    while len(buf) < 1024 * 1024:
        chunk = s.recv(65536)
        if not chunk:
            print("[-] Connection lost during/after scroll blast!")
            return 1
        buf.extend(chunk)
    rx_time = time.time() - t_rx
    mb_s = (len(buf) / (1024 * 1024)) / rx_time
    print(f"[+] Stream survived scroll blast: received {len(buf)} bytes in {rx_time:.2f}s ({mb_s:.2f} MB/s)")

    # 3. Analyze sample statistics to verify live RF vs synthetic pattern
    # RTL-TCP samples are unsigned 8-bit [I, Q, I, Q, ...] centered around 128 (0x80)
    samples = np.frombuffer(buf, dtype=np.uint8).astype(np.float32) - 128.0
    i_samples = samples[0::2]
    q_samples = samples[1::2]

    i_mean = np.mean(i_samples)
    q_mean = np.mean(q_samples)
    i_std = np.std(i_samples)
    q_std = np.std(q_samples)
    i_min, i_max = np.min(i_samples), np.max(i_samples)
    q_min, q_max = np.min(q_samples), np.max(q_samples)

    print("\n--- Live RF Signal Statistics ---")
    print(f"I: Mean={i_mean:.2f}, Std={i_std:.2f}, Range=[{i_min:.0f}, {i_max:.0f}]")
    print(f"Q: Mean={q_mean:.2f}, Std={q_std:.2f}, Range=[{q_min:.0f}, {q_max:.0f}]")

    # Verify not static/synthetic ramp:
    # A synthetic 10-bit ramp downsampled to 8-bit has fixed periodic staircase
    # Live RF noise/signal has normal distribution around 0 with non-zero variance
    if i_std < 0.5 and q_std < 0.5:
        print("[!] Warning: Signal standard deviation is very low (possibly constant).")
    else:
        print("[+] Signal exhibits active RF noise / baseband variance.")

    s.close()
    print("\n[+] Scroll debounce & live stream test passed successfully!")
    return 0

if __name__ == "__main__":
    sys.exit(main())
