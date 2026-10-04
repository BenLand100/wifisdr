#!/usr/bin/env python3
import sys
import struct

def main():
    filename = sys.argv[1] if len(sys.argv) > 1 else "/tmp/frames.bin"
    with open(filename, "rb") as f:
        data = f.read()

    total_samples = len(data) // 4
    print(f"Total samples: {total_samples} ({len(data)} bytes)")
    
    # Each sample is {int16 Q, int16 I}
    samples = struct.unpack(f"<{total_samples * 2}h", data)
    
    errors = 0
    frame_size = 16384
    num_frames = total_samples // frame_size

    for f in range(num_frames):
        frame_offset = f * frame_size
        print(f"\n--- Frame {f} (sample offset {frame_offset}) ---")
        first_i = samples[frame_offset * 2]
        first_q = samples[frame_offset * 2 + 1]
        k0 = (first_i & 0xFF) | ((first_q & 0xFF) << 8)
        print(f"  Sample 0: I={first_i} (0x{first_i & 0xFF:02X}), Q={first_q} (0x{first_q & 0xFF:02X}) -> Combined 16-bit: {k0}")

        # Check ramp continuity on combined 16-bit counter k = {Q[7:0], I[7:0]}
        discont = 0
        first_discont_idx = None
        for s in range(1, frame_size):
            prev_i = samples[(frame_offset + s - 1) * 2]
            prev_q = samples[(frame_offset + s - 1) * 2 + 1]
            prev_k = (prev_i & 0xFF) | ((prev_q & 0xFF) << 8)

            cur_i = samples[(frame_offset + s) * 2]
            cur_q = samples[(frame_offset + s) * 2 + 1]
            cur_k = (cur_i & 0xFF) | ((cur_q & 0xFF) << 8)

            expected_k = (prev_k + 1) & 0xFFFF
            if cur_k != expected_k:
                if discont < 5:
                    print(f"  Discontinuity at sample {s}: got {cur_k} (I={cur_i}, Q={cur_q}), expected {expected_k} (prev_k={prev_k})")
                if first_discont_idx is None:
                    first_discont_idx = s
                discont += 1

        if discont == 0:
            print(f"  Frame {f} Combined 16-bit Ramp: 100% PERFECT (0 discontinuities across 16384 samples) [PASS]")
        else:
            print(f"  Frame {f} Combined 16-bit Ramp: {discont} discontinuities (first at sample {first_discont_idx}) [FAIL]")

if __name__ == "__main__":
    main()
