#!/usr/bin/env python3
"""
Test tuning frequency on-the-fly while streaming IQ from rtl_tcp_server.
Simulates SDR++ interactive tuning behavior.
"""

import socket
import struct
import time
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

    # Set initial sample rate: 2.4 MSPS
    s.sendall(struct.pack(">BI", 0x02, 2400000))

    # Read some samples to confirm streaming is active
    print("[*] Draining initial stream (256 KB)...")
    drained = 0
    while drained < 256 * 1024:
        chunk = s.recv(65536)
        if not chunk:
            print("[-] Connection closed prematurely.")
            return 1
        drained += len(chunk)
    print(f"[+] Initial stream OK ({drained} bytes received)")

    # Test frequencies to tune
    test_freqs = [2412000000, 2437000000, 2462000000, 2484000000]

    for freq in test_freqs:
        print(f"\n[*] Tuning to {freq / 1e6:.3f} MHz...")
        s.sendall(struct.pack(">BI", 0x01, freq))
        time.sleep(0.1) # brief settle time

        # Receive 512 KB after tuning to verify streaming continues
        recvd = 0
        t0 = time.time()
        while recvd < 512 * 1024:
            chunk = s.recv(65536)
            if not chunk:
                print("[-] EOF received during tuning test!")
                return 1
            recvd += len(chunk)
        elapsed = time.time() - t0
        mb_sec = (recvd / (1024 * 1024)) / elapsed
        print(f"[+] Verified streaming at {freq / 1e6:.3f} MHz: {recvd} bytes in {elapsed:.2f}s ({mb_sec:.2f} MB/s)")

    print("\n[+] All frequency tuning steps verified successfully!")
    s.close()
    return 0

if __name__ == "__main__":
    sys.exit(main())
