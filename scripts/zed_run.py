#!/usr/bin/env python3
"""
WiFiSDR MicroZed Remote Execution Utility
Runs commands on the MicroZed via serial (/dev/ttyUSB0) or SSH.
"""

import sys
import time
import argparse
import serial
import subprocess

import os
DEFAULT_PORT = "/dev/ttyUSB0"
DEFAULT_BAUD = 115200
DEFAULT_IP = os.environ.get("WIFISDR_IP", "192.168.1.215")

import shutil

def run_ssh_cmd(cmd, ip=DEFAULT_IP, timeout=60.0):
    try:
        ssh_bin = ["sshpass", "-p", "root", "ssh"] if shutil.which("sshpass") else ["ssh"]
        timeout_arg = None if (timeout is not None and timeout <= 0) else timeout
        res = subprocess.run(ssh_bin + [
            "-F", "/dev/null",
            "-o", "IgnoreUnknown=WarnWeakCrypto",
            "-o", "WarnWeakCrypto=no",
            "-o", "StrictHostKeyChecking=no",
            "-o", "ConnectTimeout=2",
            f"root@{ip}", cmd
        ], capture_output=True, text=True, timeout=timeout_arg)
        if res.returncode == 255:
            # Connection failed / unreachable; fall back to serial
            return None
        if res.stdout:
            print(res.stdout, end="")
        if res.stderr:
            print(res.stderr, file=sys.stderr, end="")
        return res.returncode
    except subprocess.TimeoutExpired:
        print(f"Error: Command timed out after {timeout}s over SSH", file=sys.stderr)
        return 124
    except Exception:
        pass
    return None

def run_serial_cmd(cmd, port=DEFAULT_PORT, timeout=5.0):
    s = serial.Serial(port, DEFAULT_BAUD, timeout=1.0)
    try:
        # Read buffer first before sending interrupt
        time.sleep(0.2)
        buf = s.read(s.in_waiting or 2048).decode("utf-8", errors="replace")

        # Robust login loop until shell prompt '# ' is achieved
        for attempt in range(15):
            if "# " in buf:
                break
            if "zynq-uboot>" in buf or "MicroZed>" in buf or "Hit any key" in buf or "U-Boot" in buf:
                s.write(b"run uenvcmd\n")
                time.sleep(8.0)
            elif "login:" in buf:
                s.write(b"root\n")
                time.sleep(0.5)
            elif "Password:" in buf:
                s.write(b"root\n")
                time.sleep(0.5)
            else:
                s.write(b"\x03\n")
                time.sleep(0.3)
            buf = s.read(s.in_waiting or 2048).decode("utf-8", errors="replace")

        # Now send the actual command
        s.reset_input_buffer()
        marker = "__CMD_DONE__"
        full_cmd = f"{cmd}; echo {marker} $?\n"
        s.write(full_cmd.encode("utf-8"))

        start = time.time()
        output_lines = []
        exit_code = 0
        cmd_echoed = False

        while time.time() - start < timeout:
            line = s.readline().decode("utf-8", errors="replace")
            if not line:
                continue
            line_str = line.rstrip("\r\n")
            if not cmd_echoed and cmd in line_str:
                cmd_echoed = True
                continue
            if marker in line_str:
                parts = line_str.split(marker)
                if len(parts) > 1 and parts[1].strip().isdigit():
                    exit_code = int(parts[1].strip())
                break
            output_lines.append(line_str)

        out_text = "\n".join(output_lines).strip()
        if out_text:
            print(out_text)
        return exit_code
    finally:
        s.close()

def main():
    parser = argparse.ArgumentParser(description="WiFiSDR MicroZed Remote Execution")
    parser.add_argument("-p", "--port", default=DEFAULT_PORT, help="Serial port (default: /dev/ttyUSB0)")
    parser.add_argument("-t", "--timeout", type=float, default=60.0, help="Command timeout in seconds (0 for no timeout, default 60.0)")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="Command to run on MicroZed")

    args = parser.parse_args()
    if not args.command:
        parser.print_help()
        sys.exit(1)
    cmd_list = args.command
    if cmd_list and cmd_list[0] == "--":
        cmd_list = cmd_list[1:]
    cmd = " ".join(cmd_list)
    code = run_ssh_cmd(cmd, timeout=args.timeout)
    if code is None:
        code = run_serial_cmd(cmd, port=args.port, timeout=args.timeout)
    sys.exit(code)

if __name__ == "__main__":
    main()
