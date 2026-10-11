#!/usr/bin/env python3
"""
WiFiSDR MicroZed Reachability Probe
Non-blocking probe checking if MicroZed Dropbear SSH (port 22) has completed booting.
"""

import sys
import os
import time
import socket
import argparse

DEFAULT_IP = os.environ.get("WIFISDR_IP", "192.168.1.215")
DEFAULT_PORT = int(os.environ.get("WIFISDR_SSH_PORT", "22"))

def check_port(host, port, timeout=0.8):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except (socket.timeout, ConnectionRefusedError, OSError):
        return False

def main():
    parser = argparse.ArgumentParser(description="Probe MicroZed boot completion")
    parser.add_argument("-a", "--addr", default=DEFAULT_IP, help="Target IP address")
    parser.add_argument("-p", "--port", type=int, default=DEFAULT_PORT, help="Port to probe (default 22)")
    parser.add_argument("-t", "--timeout", type=float, default=30.0, help="Max wait timeout in seconds")
    parser.add_argument("-q", "--quiet", action="store_true", help="Quiet output")
    args = parser.parse_args()

    t_start = time.time()
    if not args.quiet:
        print(f"[*] Waiting for MicroZed ({args.addr}:{args.port}) to boot (timeout: {args.timeout}s)...", end="", flush=True)

    while time.time() - t_start < args.timeout:
        if check_port(args.addr, args.port):
            if not args.quiet:
                print(" [ONLINE]")
            return 0
        if not args.quiet:
            print(".", end="", flush=True)
        time.sleep(1.0)

    if not args.quiet:
        print(" [TIMED OUT]")
    return 1

if __name__ == "__main__":
    sys.exit(main())
