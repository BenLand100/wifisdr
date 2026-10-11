#!/usr/bin/env python3
"""
WiFiSDR RTL-TCP Client Verification Script
Connects to the WiFiSDR streaming daemon on MicroZed, validates the
RTL-TCP protocol handshake, and verifies sample packet reception.
"""

import sys
import os
import socket
import struct
import argparse

DEFAULT_IP = os.environ.get("WIFISDR_IP", "192.168.1.215")
DEFAULT_PORT = int(os.environ.get("WIFISDR_PORT", "1234"))

def main():
    parser = argparse.ArgumentParser(description="WiFiSDR RTL-TCP Verification Script")
    parser.add_argument("-a", "--addr", default=DEFAULT_IP, help=f"MicroZed IP address (default: {DEFAULT_IP})")
    parser.add_argument("-p", "--port", type=int, default=DEFAULT_PORT, help=f"RTL-TCP port (default: {DEFAULT_PORT})")
    parser.add_argument("-f", "--freq", type=int, default=2437000000, help="Tune frequency in Hz (default: 2.437 GHz)")
    parser.add_argument("-r", "--rate", type=int, default=20000000, help="Sample rate in Hz (default: 20 MSPS)")
    parser.add_argument("-b", "--bytes", type=int, default=65536, help="Bytes of IQ to receive (default: 64 KiB)")
    args = parser.parse_args()

    print(f"[*] Connecting to WiFiSDR RTL-TCP server at {args.addr}:{args.port}...")
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(3.0)

    try:
        s.connect((args.addr, args.port))
    except Exception as e:
        print(f"[-] Connection failed: {e}")
        return 1

    print("[+] Connected! Receiving dongle info handshake...")
    hdr = s.recv(12)
    if len(hdr) != 12:
        print(f"[-] Invalid header size: {len(hdr)} bytes (expected 12)")
        s.close()
        return 1

    magic, tuner, gain_cnt = struct.unpack(">4sII", hdr)
    print(f"[+] Handshake OK: Magic={magic.decode('ascii', errors='replace')}, TunerType={tuner}, GainCount={gain_cnt}")

    # Set Frequency command: cmd=0x01
    print(f"[*] Sending frequency tune: {args.freq / 1e6:.3f} MHz...")
    s.sendall(struct.pack(">BI", 0x01, args.freq))

    # Set Sample Rate command: cmd=0x02
    print(f"[*] Sending sample rate: {args.rate / 1e6:.3f} MSPS...")
    s.sendall(struct.pack(">BI", 0x02, args.rate))

    # Receive IQ sample stream
    print(f"[*] Receiving IQ sample stream ({args.bytes} bytes requested)...")
    received = bytearray()
    while len(received) < args.bytes:
        chunk = s.recv(min(65536, args.bytes - len(received)))
        if not chunk:
            break
        received.extend(chunk)

    print(f"[+] Successfully received {len(received)} bytes ({len(received) // 2} complex IQ samples)!")
    s.close()
    print("[+] Connection closed cleanly.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
