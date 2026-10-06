#!/usr/bin/env python3
"""
WiFiSDR MicroZed File Copy Utility (SCP with Serial Fallback)
Copies files to and from the MicroZed target over SSH/SCP, automatically
falling back to serial console (/dev/ttyUSB0) using base64 streaming if
SSH is unreachable.
"""

import os
import sys
import time
import shutil
import hashlib
import argparse
import subprocess
import base64
import serial

DEFAULT_PORT = "/dev/ttyUSB0"
DEFAULT_BAUD = 115200
DEFAULT_IP = os.environ.get("WIFISDR_IP", "192.168.1.215")

def md5_file(filepath):
    h = hashlib.md5()
    with open(filepath, "rb") as f:
        while chunk := f.read(65536):
            h.update(chunk)
    return h.hexdigest()

def try_scp_upload(local_path, remote_path, ip=DEFAULT_IP):
    scp_bin = ["sshpass", "-p", "root", "scp"] if shutil.which("sshpass") else ["scp"]
    cmd = scp_bin + [
        "-F", "/dev/null",
        "-O",
        "-o", "IgnoreUnknown=WarnWeakCrypto",
        "-o", "WarnWeakCrypto=no",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "ConnectTimeout=2",
        local_path, f"root@{ip}:{remote_path}"
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=10.0)
        return res.returncode == 0
    except Exception:
        return False

def try_scp_download(remote_path, local_path, ip=DEFAULT_IP):
    scp_bin = ["sshpass", "-p", "root", "scp"] if shutil.which("sshpass") else ["scp"]
    cmd = scp_bin + [
        "-F", "/dev/null",
        "-O",
        "-o", "IgnoreUnknown=WarnWeakCrypto",
        "-o", "WarnWeakCrypto=no",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "ConnectTimeout=2",
        f"root@{ip}:{remote_path}", local_path
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=10.0)
        return res.returncode == 0
    except Exception:
        return False

def get_serial_session(port=DEFAULT_PORT):
    s = serial.Serial(port, DEFAULT_BAUD, timeout=1.0)
    s.write(b"\x03\n")
    time.sleep(0.2)
    buf = s.read(s.in_waiting or 2048).decode("utf-8", errors="replace")
    for _ in range(10):
        if "# " in buf:
            break
        if "login:" in buf:
            s.write(b"root\n")
            time.sleep(0.5)
        elif "Password:" in buf:
            s.write(b"root\n")
            time.sleep(0.5)
        else:
            s.write(b"\n")
            time.sleep(0.3)
        buf = s.read(s.in_waiting or 2048).decode("utf-8", errors="replace")
    return s

def serial_upload(local_path, remote_path, port=DEFAULT_PORT):
    size = os.path.getsize(local_path)
    local_md5 = md5_file(local_path)
    print(f"[*] Uploading {local_path} ({size} bytes) via serial console ({port})...")
    if size > 100000:
        print(f"[!] Warning: File is {size} bytes. Serial upload at 115200 baud will take ~{int(size / 10000)}s.")

    s = get_serial_session(port)
    try:
        remote_dir = os.path.dirname(remote_path)
        if remote_dir:
            s.write(f"mkdir -p {remote_dir}\n".encode("utf-8"))
            time.sleep(0.2)

        s.write(b"stty -echo\n")
        time.sleep(0.2)
        s.reset_input_buffer()

        with open(local_path, "rb") as f:
            raw_data = f.read()
        b64_str = base64.b64encode(raw_data).decode("ascii")

        # Stream via heredoc
        heredoc_cmd = f"cat << '__EOF__' | base64 -d > {remote_path}\n{b64_str}\n__EOF__\n"
        s.write(heredoc_cmd.encode("utf-8"))
        time.sleep(max(0.5, size / 10000.0))

        # Check MD5
        s.reset_input_buffer()
        s.write(f"md5sum {remote_path}; stty echo\n".encode("utf-8"))
        time.sleep(0.5)
        out = s.read(s.in_waiting or 1024).decode("utf-8", errors="replace")

        remote_md5 = ""
        for line in out.splitlines():
            parts = line.strip().split()
            if parts and len(parts[0]) == 32 and all(c in "0123456789abcdefABCDEF" for c in parts[0]):
                remote_md5 = parts[0]
                break

        if remote_md5.lower() == local_md5.lower():
            print(f"[+] Serial transfer complete! MD5 verified: {local_md5}")
            return True
        else:
            print(f"[-] MD5 mismatch! Local: {local_md5}, Remote: '{remote_md5}'")
            return False
    finally:
        s.close()

def serial_download(remote_path, local_path, port=DEFAULT_PORT):
    print(f"[*] Downloading MicroZed:{remote_path} via serial console ({port})...")
    s = get_serial_session(port)
    try:
        s.write(b"stty -echo\n")
        time.sleep(0.2)
        s.reset_input_buffer()

        marker_start = "__B64_START__"
        marker_end = "__B64_END__"
        cmd = f"echo {marker_start}; base64 {remote_path}; echo {marker_end}; stty echo\n"
        s.write(cmd.encode("utf-8"))

        start = time.time()
        capturing = False
        b64_lines = []
        while time.time() - start < 60.0:
            line = s.readline().decode("utf-8", errors="replace")
            if not line:
                continue
            line_str = line.strip()
            if marker_start in line_str:
                capturing = True
                continue
            if marker_end in line_str:
                break
            if capturing and line_str:
                b64_lines.append(line_str)

        if not b64_lines:
            print("[-] Error: Failed to capture remote base64 data.")
            return False

        b64_data = "".join(b64_lines)
        file_bytes = base64.b64decode(b64_data)

        local_dir = os.path.dirname(local_path)
        if local_dir:
            os.makedirs(local_dir, exist_ok=True)
        with open(local_path, "wb") as f:
            f.write(file_bytes)

        local_md5 = md5_file(local_path)
        print(f"[+] Serial download complete ({len(file_bytes)} bytes)! MD5: {local_md5}")
        return True
    finally:
        s.close()

def main():
    parser = argparse.ArgumentParser(description="WiFiSDR MicroZed File Copy Utility")
    parser.add_argument("-p", "--port", default=DEFAULT_PORT, help="Serial port fallback (default: /dev/ttyUSB0)")
    parser.add_argument("src", help="Source file (use :<path> for remote)")
    parser.add_argument("dst", help="Destination file (use :<path> for remote)")

    args = parser.parse_args()

    src_is_remote = args.src.startswith(":")
    dst_is_remote = args.dst.startswith(":")

    if src_is_remote and dst_is_remote:
        print("[-] Error: Both source and destination cannot be remote.")
        sys.exit(1)
    if not src_is_remote and not dst_is_remote:
        print("[-] Error: One of source or destination must start with ':' (denoting MicroZed path).")
        sys.exit(1)

    if dst_is_remote:
        local_path = args.src
        remote_path = args.dst[1:]
        if not os.path.exists(local_path):
            print(f"[-] Error: Local source file '{local_path}' does not exist.")
            sys.exit(1)

        print(f"[*] Copying {local_path} -> MicroZed:{remote_path}")
        if try_scp_upload(local_path, remote_path):
            print("[+] Transferred successfully via SCP.")
            sys.exit(0)
        print("[!] SCP unavailable; falling back to serial base64 streaming...")
        ok = serial_upload(local_path, remote_path, port=args.port)
        sys.exit(0 if ok else 1)
    else:
        remote_path = args.src[1:]
        local_path = args.dst
        print(f"[*] Copying MicroZed:{remote_path} -> {local_path}")
        if try_scp_download(remote_path, local_path):
            print("[+] Transferred successfully via SCP.")
            sys.exit(0)
        print("[!] SCP unavailable; falling back to serial base64 streaming...")
        ok = serial_download(remote_path, local_path, port=args.port)
        sys.exit(0 if ok else 1)

if __name__ == "__main__":
    main()
