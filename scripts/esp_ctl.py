#!/usr/bin/env python3
"""
WiFiSDR ESP32-S3 Control Utility
Communicates with the ESP32-S3 over USB-Serial-JTAG (/dev/ttyACM0).
"""

import sys
import time
import argparse
import serial

import glob
import os

DEFAULT_PORT = "/dev/ttyACM0"
DEFAULT_BAUD = 115200

def get_serial(port, timeout=1.0):
    if port.startswith("socket://") or port.startswith("rfc2217://"):
        return serial.serial_for_url(port, timeout=timeout)
    if not os.path.exists(port):
        matches = sorted(glob.glob("/dev/ttyACM*"))
        if matches:
            port = matches[0]
    return serial.Serial(port, DEFAULT_BAUD, timeout=timeout)

def send_cmd(port, cmd, timeout=1.0):
    with get_serial(port, timeout) as s:
        s.reset_input_buffer()
        s.write((cmd.strip() + "\n").encode("utf-8"))
        s.flush()
        line = s.readline().decode("utf-8", errors="replace").strip()
        # Read any remaining output lines
        time.sleep(0.05)
        extra = []
        while s.in_waiting > 0:
            l = s.readline().decode("utf-8", errors="replace").strip()
            if l:
                extra.append(l)
        if extra:
            return line + "\n" + "\n".join(extra)
        return line

def main():
    parser = argparse.ArgumentParser(description="WiFiSDR ESP32 Control Utility")
    parser.add_argument("-p", "--port", default=DEFAULT_PORT, help="Serial port (default: /dev/ttyACM0)")
    parser.add_argument("command", choices=["ping", "status", "start", "stop", "freq", "gain", "raw"], help="Command")
    parser.add_argument("arg", nargs="?", default=None, help="Argument for freq/gain/raw")

    args = parser.parse_args()

    if args.command == "ping":
        resp = send_cmd(args.port, "PING")
        print(resp)
    elif args.command == "status":
        resp = send_cmd(args.port, "STATUS")
        print(resp)
    elif args.command == "start":
        resp = send_cmd(args.port, "START")
        print(resp)
    elif args.command == "stop":
        resp = send_cmd(args.port, "STOP")
        print(resp)
    elif args.command == "freq":
        if not args.arg:
            print("Error: freq requires frequency in Hz (e.g. 2412000000)")
            sys.exit(1)
        resp = send_cmd(args.port, f"FREQ {args.arg}")
        print(resp)
    elif args.command == "gain":
        if not args.arg:
            print("Error: gain requires gain value (0..63)")
            sys.exit(1)
        resp = send_cmd(args.port, f"GAIN {args.arg}")
        print(resp)
    elif args.command == "raw":
        if not args.arg:
            print("Error: raw requires command string")
            sys.exit(1)
        resp = send_cmd(args.port, args.arg)
        print(resp)

if __name__ == "__main__":
    main()
