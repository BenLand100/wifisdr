#!/usr/bin/env python3
"""
WiFiSDR Sub-ADC Interleaving & Artifact Verification Script

Connects to rtl_tcp_server, streams IQ samples at requested rate and frequency,
and analyzes the time-interleaved sub-ADC offset mismatch and spectral spurs.
"""

import sys
import socket
import struct
import argparse
import numpy as np

def main():
    parser = argparse.ArgumentParser(description="WiFiSDR Sub-ADC Artifact Analyzer")
    parser.add_argument("-a", "--address", default="192.168.1.215", help="RTL-TCP server IP")
    parser.add_argument("-p", "--port", type=int, default=1234, help="RTL-TCP server port")
    parser.add_argument("-f", "--freq", type=int, default=2437000000, help="Tuning frequency in Hz")
    parser.add_argument("-r", "--rate", type=int, default=2500000, help="Sample rate in Hz")
    parser.add_argument("-b", "--bytes", type=int, default=1048576, help="Bytes to capture (default 1MB)")
    args = parser.parse_args()

    print(f"[*] Connecting to WiFiSDR at {args.address}:{args.port}...")
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.connect((args.address, args.port))

    hdr = s.recv(12)
    if len(hdr) < 12 or hdr[:4] != b"RTL0":
        print(f"[-] Invalid handshake: {hdr}")
        sys.exit(1)
    print(f"[+] Handshake OK: Magic={hdr[:4].decode('ascii')}")

    print(f"[*] Setting sample rate: {args.rate / 1e6:.3f} MSPS...")
    s.sendall(struct.pack(">BI", 0x02, args.rate))

    print(f"[*] Tuning frequency: {args.freq / 1e6:.3f} MHz...")
    s.sendall(struct.pack(">BI", 0x01, args.freq))

    print(f"[*] Capturing {args.bytes} bytes of IQ data...")
    data = bytearray()
    while len(data) < args.bytes:
        chunk = s.recv(65536)
        if not chunk:
            break
        data.extend(chunk)
    s.close()

    print(f"[+] Captured {len(data)} bytes ({len(data)//2} IQ sample pairs).")
    raw = np.frombuffer(data, dtype=np.uint8).astype(np.float32) - 128.0
    i_all = raw[0::2]
    q_all = raw[1::2]

    # Evaluate settled data after initial 10,000 samples to allow EMA tracking to converge
    skip = min(10000, len(i_all) // 2)
    i_eval = i_all[skip:]
    q_eval = q_all[skip:]

    print(f"\n=== Sub-ADC Offset Symmetry Analysis (After {skip} sample settling) ===")
    even_i_mean = np.mean(i_eval[0::2])
    odd_i_mean  = np.mean(i_eval[1::2])
    even_q_mean = np.mean(q_eval[0::2])
    odd_q_mean  = np.mean(q_eval[1::2])
    delta_i = abs(even_i_mean - odd_i_mean)
    delta_q = abs(even_q_mean - odd_q_mean)

    print(f"  Even Phase: I_mean = {even_i_mean:+6.2f}, Q_mean = {even_q_mean:+6.2f}")
    print(f"  Odd  Phase: I_mean = {odd_i_mean:+6.2f}, Q_mean = {odd_q_mean:+6.2f}")
    print(f"  Offset Mismatch: Delta_I = {delta_i:5.2f} LSB, Delta_Q = {delta_q:5.2f} LSB")

    # Spectral Analysis
    fft_len = 2048
    w = np.hanning(fft_len)
    num_ffts = len(i_eval) // fft_len
    psd = np.zeros(fft_len)
    for k in range(num_ffts):
        chunk = (i_eval[k*fft_len:(k+1)*fft_len] + 1j * q_eval[k*fft_len:(k+1)*fft_len]) * w
        psd += np.abs(np.fft.fftshift(np.fft.fft(chunk)))**2
    psd = 10 * np.log10((psd / max(num_ffts, 1)) + 1e-12)

    center = fft_len // 2
    noise_floor = np.median(psd)
    dc_prom = psd[center] - noise_floor
    nyq_prom = max(psd[0], psd[-1]) - noise_floor
    max_peak = np.max(psd)
    max_prom = max_peak - noise_floor

    print(f"\n=== Spectral Spur & Waterfall Purity Analysis ===")
    print(f"  Median Noise Floor:    {noise_floor:6.2f} dB")
    print(f"  DC Prominence (0 Hz):  {dc_prom:+6.2f} dB (Bin {center})")
    print(f"  Nyquist Spur Prominence: {nyq_prom:+6.2f} dB (Bins 0 & {fft_len-1})")
    print(f"  Maximum Spur in Band:  {max_prom:+6.2f} dB")

    # Find and print top 10 peaks in the band:
    peaks = []
    bin_width_khz = (args.rate / fft_len) / 1e3
    for b in range(1, fft_len - 1):
        if psd[b] > psd[b-1] and psd[b] > psd[b+1]:
            prom = psd[b] - noise_floor
            f_khz = (b - center) * bin_width_khz
            peaks.append((b, f_khz, psd[b], prom))
    
    print("\n  Top 10 Detected Spectral Peaks:")
    for b, f, p, prom in sorted(peaks, key=lambda x: x[3], reverse=True)[:10]:
        print(f"    Bin {b:4d} ({f:+8.1f} kHz): Power = {p:6.1f} dB (Prominence: {prom:+5.1f} dB)")

    # Autocorrelation check: lag 1 vs lag 2
    r_i = [np.corrcoef(i_eval[:-lag], i_eval[lag:])[0, 1] for lag in range(1, 9)]
    r_q = [np.corrcoef(q_eval[:-lag], q_eval[lag:])[0, 1] for lag in range(1, 9)]
    print(f"\n=== Autocorrelation (Lag 1..8) ===")
    print("  Lag:   " + " ".join([f"{l:5d}" for l in range(1, 9)]))
    print("  I:     " + " ".join([f"{c:+5.2f}" for c in r_i]))
    print("  Q:     " + " ".join([f"{c:+5.2f}" for c in r_q]))

    pass_criteria = (delta_i < 2.0 and delta_q < 2.0 and nyq_prom < 6.0)
    print(f"\nSub-ADC Artifact Status: [{'PASS' if pass_criteria else 'FAIL'}]")
    return 0 if pass_criteria else 1

if __name__ == "__main__":
    sys.exit(main())
