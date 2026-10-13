#!/usr/bin/env python3
"""
WiFiSDR Stream & Spectral Analysis Tool.
Measures real throughput, packet rate, DC carrier prominence, and filter responses.
"""
import socket
import struct
import time
import sys
import numpy as np

SERVER_IP = "192.168.1.215"
PORT = 1234

def main():
    rate_hz = 2500000
    freq_hz = 2437000000
    gain_tenth_db = None
    if len(sys.argv) > 1:
        rate_hz = int(sys.argv[1])
    if len(sys.argv) > 2:
        freq_hz = int(sys.argv[2])
    if len(sys.argv) > 3:
        gain_tenth_db = int(sys.argv[3])

    print(f"[*] Connecting to {SERVER_IP}:{PORT}...")
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(5.0)
    s.connect((SERVER_IP, PORT))

    hdr = s.recv(12)
    magic, tuner, gain_cnt = struct.unpack(">4sII", hdr)
    print(f"[+] Handshake OK: {magic.decode('ascii', errors='replace')}, Tuner={tuner}")

    print(f"[*] Requesting rate={rate_hz} Hz ({rate_hz/1e6:.3f} MSPS), freq={freq_hz} Hz ({freq_hz/1e6:.3f} MHz)...")
    s.sendall(struct.pack(">BI", 0x02, rate_hz))
    s.sendall(struct.pack(">BI", 0x01, freq_hz))
    if gain_tenth_db is not None:
        print(f"[*] Setting tuner gain: {gain_tenth_db/10.0:.1f} dB (param={gain_tenth_db})...")
        s.sendall(struct.pack(">BI", 0x04, gain_tenth_db))
    time.sleep(0.15)

    # Drain buffer
    s.setblocking(False)
    try:
        while s.recv(65536): pass
    except Exception:
        pass
    s.setblocking(True)

    # Capture 4 MB of stream
    target_bytes = 4 * 1024 * 1024
    buf = bytearray()
    print(f"[*] Capturing {target_bytes / (1024*1024):.1f} MB of IQ data...")
    t0 = time.time()
    while len(buf) < target_bytes:
        chunk = s.recv(65536)
        if not chunk:
            print("[-] Premature disconnect!")
            break
        buf.extend(chunk)
    t1 = time.time()
    s.close()

    dt = t1 - t0
    total_bytes = len(buf)
    mb_s = (total_bytes / (1024 * 1024)) / dt
    samples_total = total_bytes // 2
    msps = samples_total / (dt * 1e6)
    expected_mb_s = (rate_hz * 2) / (1024 * 1024)

    print("\n=== Throughput & Rate Analysis ===")
    print(f"Captured: {total_bytes} bytes in {dt:.3f}s")
    print(f"Measured Data Rate:   {mb_s:6.2f} MB/s (Expected: {expected_mb_s:6.2f} MB/s, Ratio: {mb_s/expected_mb_s*100:5.1f}%)")
    print(f"Measured Sample Rate: {msps:6.3f} MSPS (Expected: {rate_hz/1e6:6.3f} MSPS, Ratio: {msps/(rate_hz/1e6)*100:5.1f}%)")

    # Analyze samples
    raw = np.frombuffer(buf[:2*1048576], dtype=np.uint8).astype(np.float32) - 128.0
    i_raw = raw[0::2]
    q_raw = raw[1::2]
    iq_raw = i_raw + 1j * q_raw

    fft_len = 2048
    w = np.hanning(fft_len)
    num_ffts = len(iq_raw) // fft_len

    def compute_psd(complex_data):
        psd = np.zeros(fft_len)
        for k in range(num_ffts):
            chunk = complex_data[k*fft_len : (k+1)*fft_len] * w
            psd += np.abs(np.fft.fftshift(np.fft.fft(chunk)))**2
        return 10 * np.log10((psd / num_ffts) + 1e-12)

    psd_raw = compute_psd(iq_raw)
    noise_floor = np.mean(np.concatenate([psd_raw[:850], psd_raw[1200:]]))
    dc_bin = fft_len // 2

    print("\n=== Spectral & DC Offset Analysis ===")
    print(f"I Channel: Mean={np.mean(i_raw):6.2f}, Std={np.std(i_raw):6.2f}, Range=[{np.min(i_raw):.0f}, {np.max(i_raw):.0f}]")
    print(f"Q Channel: Mean={np.mean(q_raw):6.2f}, Std={np.std(q_raw):6.2f}, Range=[{np.min(q_raw):.0f}, {np.max(q_raw):.0f}]")
    print(f"Average Noise Floor:    {noise_floor:6.2f} dB")
    print(f"Raw DC (0 Hz bin {dc_bin}):   {psd_raw[dc_bin]:6.2f} dB (Prominence: {psd_raw[dc_bin] - noise_floor:+6.2f} dB)")

    # Print center bin profile (divot check: bins -5 to +5 around DC)
    bin_width_khz = (rate_hz / fft_len) / 1e3
    print("\n=== Center Bins Profile (Divot Analysis) ===")
    divot_str = []
    for offset in range(-5, 6):
        b = dc_bin + offset
        f_khz = offset * bin_width_khz
        diff = psd_raw[b] - noise_floor
        divot_str.append(f"{f_khz:+.1f}kHz:{diff:+.1f}dB")
    print("  " + "  ".join(divot_str))

    # Auto-correlation inspection (lags 1..16)
    print("\n=== Temporal Autocorrelation & Artifact Inspection ===")
    r_i = [np.corrcoef(i_raw[:-lag], i_raw[lag:])[0, 1] for lag in range(1, 17)]
    r_q = [np.corrcoef(q_raw[:-lag], q_raw[lag:])[0, 1] for lag in range(1, 17)]
    print("Lag (samples):   " + " ".join([f"{l:5d}" for l in range(1, 9)]))
    print("I Correlation:   " + " ".join([f"{c:+5.2f}" for c in r_i[:8]]))
    print("Q Correlation:   " + " ".join([f"{c:+5.2f}" for c in r_q[:8]]))
    print("Lag (samples):   " + " ".join([f"{l:5d}" for l in range(9, 17)]))
    print("I Correlation:   " + " ".join([f"{c:+5.2f}" for c in r_i[8:]]))
    print("Q Correlation:   " + " ".join([f"{c:+5.2f}" for c in r_q[8:]]))

    # Print first 16 IQ samples
    print("\nFirst 16 IQ sample pairs [I, Q]:")
    for idx in range(16):
        print(f"  [{idx:2d}] I={i_raw[idx]:+6.1f}, Q={q_raw[idx]:+6.1f}")

    # Test IIR DC blocker filter across various cutoffs
    print("\n=== DC Blocker Filter Evaluation ===")
    for shift in [4, 5, 6, 7]:
        alpha = 1.0 / (1 << shift)
        yi = np.zeros_like(i_raw)
        yq = np.zeros_like(q_raw)
        prev_xi, prev_yi = 0.0, 0.0
        prev_xq, prev_yq = 0.0, 0.0
        for k in range(len(i_raw)):
            cur_xi = i_raw[k]
            cur_yi = cur_xi - prev_xi + prev_yi * (1.0 - alpha)
            yi[k] = cur_yi
            prev_xi, prev_yi = cur_xi, cur_yi

            cur_xq = q_raw[k]
            cur_yq = cur_xq - prev_xq + prev_yq * (1.0 - alpha)
            yq[k] = cur_yq
            prev_xq, prev_yq = cur_xq, cur_yq

        psd_filt = compute_psd(yi + 1j * yq)
        fc_hz = rate_hz / ((1 << shift) * 2.0 * np.pi)
        prom = psd_filt[dc_bin] - noise_floor
        print(f"Shift {shift:2d} (fc={fc_hz/1e3:5.1f} kHz): DC={psd_filt[dc_bin]:6.2f} dB, Prominence={prom:+6.2f} dB")

    # Fixed-point Q16 implementation test
    print("\n=== Fixed-Point Q16 Integer Filter Evaluation ===")
    for shift in [4, 5, 6]:
        acc_i = 0
        prev_xi = 0
        acc_q = 0
        prev_xq = 0
        yi = np.zeros_like(i_raw)
        yq = np.zeros_like(q_raw)
        for k in range(len(i_raw)):
            xi = int(round(i_raw[k]))
            acc_i += ((xi - prev_xi) << 16) - (acc_i >> shift)
            prev_xi = xi
            yi[k] = (acc_i + 32768) >> 16

            xq = int(round(q_raw[k]))
            acc_q += ((xq - prev_xq) << 16) - (acc_q >> shift)
            prev_xq = xq
            yq[k] = (acc_q + 32768) >> 16

        psd_q16 = compute_psd(yi + 1j * yq)
        prom = psd_q16[dc_bin] - noise_floor
        print(f"Q16 Shift {shift}: DC={psd_q16[dc_bin]:6.2f} dB, Prominence={prom:+6.2f} dB, Mean=[{np.mean(yi):.3f}, {np.mean(yq):.3f}]")

    # Ultra-narrow EMA DC Subtractor test (preserving adjacent bins, eliminating divot)
    print("\n=== Narrow EMA DC Subtractor Evaluation (No Divot) ===")
    for shift in [12, 14, 16]:
        mean_acc_i = 0
        mean_acc_q = 0
        yi = np.zeros_like(i_raw)
        yq = np.zeros_like(q_raw)
        for k in range(len(i_raw)):
            xi = int(round(i_raw[k]))
            mean_acc_i += ((xi << 16) - mean_acc_i) >> shift
            yi[k] = xi - ((mean_acc_i + 32768) >> 16)

            xq = int(round(q_raw[k]))
            mean_acc_q += ((xq << 16) - mean_acc_q) >> shift
            yq[k] = xq - ((mean_acc_q + 32768) >> 16)

        psd_ema = compute_psd(yi + 1j * yq)
        prom = psd_ema[dc_bin] - noise_floor
        # Check neighboring bin dip (divot check: bins +-1 to +-10)
        adj_pwr = np.mean(np.concatenate([psd_ema[dc_bin-10:dc_bin-1], psd_ema[dc_bin+2:dc_bin+11]]))
        fc_hz = rate_hz / ((1 << shift) * 2.0 * np.pi)
        print(f"EMA Shift {shift:2d} (fc={fc_hz:6.1f} Hz): DC={psd_ema[dc_bin]:6.2f} dB, Prom={prom:+6.2f} dB, AdjFloorDip={adj_pwr - noise_floor:+6.2f} dB")

if __name__ == "__main__":
    main()
