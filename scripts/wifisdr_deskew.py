#!/usr/bin/env python3
"""
WiFiSDR Dynamic MMCM Phase & Deskew Calibration Tool
Sweeps the 240 MHz IDDR sampling clock phase via the PL dynamic phase shift
controller (14.88 ps/step), monitors framing/checksum/reorder errors, finds
the valid data eye window, and centers the sampling edge.
"""

import sys
import time
import subprocess
import re
import argparse

def run_remote(cmd):
    """Execute command on MicroZed via zed_run.py."""
    res = subprocess.run(["./scripts/zed_run.py", cmd], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return res.stdout

def parse_diag(output):
    """Parse wifisdr-ctl status output into a dictionary."""
    data = {
        "locked": False,
        "active": False,
        "l0_framing": 999,
        "l1_framing": 999,
        "l0_csum": 999,
        "l1_csum": 999,
        "reorder_lost": 999,
        "reorder_discarded": 999,
        "phase_steps": 0,
    }
    for line in output.splitlines():
        if "MMCM PLL Status:" in line and "LOCKED" in line:
            data["locked"] = True
        if "Stream Activity:" in line and "ACTIVE" in line:
            data["active"] = True
        if "Link Errors" in line:
            m = re.search(r"L0 Framing=(\d+),\s*L1 Framing=(\d+)\s*\|\s*L0 Csum=(\d+),\s*L1 Csum=(\d+)", line)
            if m:
                data["l0_framing"] = int(m.group(1))
                data["l1_framing"] = int(m.group(2))
                data["l0_csum"] = int(m.group(3))
                data["l1_csum"] = int(m.group(4))
        if "Reorder Stats" in line:
            m = re.search(r"Lost=(\d+),\s*Discarded=(\d+)", line)
            if m:
                data["reorder_lost"] = int(m.group(1))
                data["reorder_discarded"] = int(m.group(2))
        if "MMCM Phase" in line:
            m = re.search(r"Steps=(-?\d+)", line)
            if m:
                data["phase_steps"] = int(m.group(1))
    return data

def main():
    parser = argparse.ArgumentParser(description="WiFiSDR Phase Calibration & Deskew")
    parser.add_argument("--step-size", type=int, default=10, help="Phase sweep step size (default: 10 steps = ~149 ps)")
    parser.add_argument("--dwell", type=float, default=0.25, help="Dwell time per phase point in seconds (default: 0.25s)")
    parser.add_argument("--scan-range", type=int, default=280, help="Total phase steps to scan across 1 period (default: 280)")
    parser.add_argument("--apply", action="store_true", help="Automatically center phase in optimal window")
    args = parser.parse_args()

    print("=== WiFiSDR MMCM Dynamic Phase Calibration ===")
    
    # Check baseline status
    out = run_remote("wifisdr-ctl -s")
    diag = parse_diag(out)
    if not diag["locked"]:
        print("ERROR: PL MMCM is not locked! Check 20 MHz forwarded clock.")
        sys.exit(1)
    if not diag["active"]:
        print("WARNING: Stream is not active. Attempting to start ESP32 streaming...")
        subprocess.run(["./scripts/esp_ctl.py", "start"])
        time.sleep(0.5)

    # 1. Reset phase tracking to 0
    print("Resetting phase tracking counter to 0...")
    run_remote("wifisdr-ctl --phase-reset")

    total_steps = args.scan_range
    step_size = args.step_size
    num_points = total_steps // step_size

    results = []
    print(f"\nSweeping {num_points} phase points ({total_steps} steps, ~{total_steps*14.88:.0f} ps total)...")
    print(f"{'Step':>6} | {'Phase (deg)':>11} | {'L0 Frame':>8} {'L1 Frame':>8} | {'L0 Csum':>7} {'L1 Csum':>7} | {'Reorder Lost':>12} | {'Quality':>8}")
    print("-" * 75)

    current_pos = 0
    for i in range(num_points + 1):
        # Reset counters on FPGA
        run_remote("wifisdr-ctl -R")
        time.sleep(args.dwell)
        out = run_remote("wifisdr-ctl -s")
        d = parse_diag(out)

        total_errs = d["l0_framing"] + d["l1_framing"] + d["l0_csum"] + d["l1_csum"] + d["reorder_lost"]
        deg = (current_pos * 14.88 * 360.0) / 4166.7
        qual = "PERFECT" if total_errs == 0 else ("GOOD" if total_errs < 5 else "BAD")

        print(f"{current_pos:6d} | {deg:10.1f}° | {d['l0_framing']:8d} {d['l1_framing']:8d} | {d['l0_csum']:7d} {d['l1_csum']:7d} | {d['reorder_lost']:12d} | {qual:>8}")
        results.append((current_pos, total_errs))

        if i < num_points:
            run_remote(f"wifisdr-ctl --phase-step {step_size}")
            current_pos += step_size

    # Analyze results to find largest consecutive zero-error window
    zero_runs = []
    current_run = []
    for pos, errs in results:
        if errs == 0:
            current_run.append(pos)
        else:
            if current_run:
                zero_runs.append(current_run)
                current_run = []
    if current_run:
        zero_runs.append(current_run)

    if not zero_runs:
        print("\n[!] No completely error-free window found in scan. Finding minimum error region...")
        best_pos, min_err = min(results, key=lambda x: x[1])
        optimal_pos = best_pos
        print(f"    Minimum error position: {best_pos} steps (Total errors: {min_err})")
    else:
        longest_run = max(zero_runs, key=len)
        optimal_pos = (longest_run[0] + longest_run[-1]) // 2
        print(f"\n[+] Found error-free window from {longest_run[0]} to {longest_run[-1]} steps (width: {longest_run[-1] - longest_run[0]} steps = ~{(longest_run[-1] - longest_run[0])*14.88:.1f} ps)")
        print(f"[+] Optimal center phase: {optimal_pos} steps (~{optimal_pos*14.88:.1f} ps, ~{(optimal_pos*14.88*360)/4166.7:.1f}°)")

    # Move from current_pos to optimal_pos
    delta = optimal_pos - current_pos
    print(f"\nAdjusting phase to optimal center (delta: {delta:+d} steps)...")
    if delta != 0:
        run_remote(f"wifisdr-ctl --phase-step {delta}")

    # Final verification
    run_remote("wifisdr-ctl -R")
    time.sleep(1.0)
    final_out = run_remote("wifisdr-ctl -s")
    final_diag = parse_diag(final_out)
    print("\n--- Final Tuned Status ---")
    print(f"  MMCM Phase:   {final_diag['phase_steps']} steps")
    print(f"  Framing Errs: L0={final_diag['l0_framing']}, L1={final_diag['l1_framing']}")
    print(f"  Csum Errs:    L0={final_diag['l0_csum']}, L1={final_diag['l1_csum']}")
    print(f"  Reorder Lost: {final_diag['reorder_lost']}")
    if final_diag['l0_framing'] == 0 and final_diag['l1_framing'] == 0 and final_diag['l0_csum'] == 0 and final_diag['l1_csum'] == 0:
        print("\n>>> CALIBRATION SUCCESS: 0 errors detected! Bus timing is aligned! <<<")
    else:
        print("\n>>> Tuning complete. Check fine deskew if residual errors remain. <<<")

if __name__ == "__main__":
    main()
