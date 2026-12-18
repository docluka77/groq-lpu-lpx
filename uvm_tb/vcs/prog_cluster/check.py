#!/usr/bin/env python3
"""Audit compiled IMEM RTL readbacks against independent PyTorch matmul reference."""
import json
from pathlib import Path
import re
import sys
import numpy as np


def reconstruct_and_check(mode_dir: Path, sim_log: Path, expect_crc: bool) -> dict:
    text = sim_log.read_text(errors="replace")
    summary_m = re.search(r"\[NEW_UVM_PASS\] (.*)", text)
    if not summary_m:
        raise AssertionError(f"Missing NEW_UVM_PASS in {sim_log}")
    totals = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", summary_m.group(1))}
    if expect_crc and totals["crc_recovered"] == 0:
        raise AssertionError("Expected nonzero CRC recoveries")

    # Parse actual RTL readback events
    rtl_obs = {}
    for cyc, chip, hx in re.findall(r"^READBACK cyc=(\d+) chip=(\d+) data=([0-9a-fA-F]{32})$", text, re.M):
        key = (int(cyc), int(chip))
        assert key not in rtl_obs
        rtl_obs[key] = bytes.fromhex(hx)[::-1]  # byte 0 = lane 0

    report = json.loads((mode_dir / "compile_report.json").read_text())
    torch_ref = json.loads((mode_dir / "torch_ref.json").read_text())
    use_dual = bool(report["stats"]["use_dual_mxm"])

    # Reconstruct 32-bit exact dot products from expected_readback metadata order
    # Group by (op, tile, user, mxm) using compile_report / expected_readback lines
    exp_lines = (mode_dir / "expected_readback.txt").read_text().splitlines()
    assert len(rtl_obs) == len(exp_lines), f"obs={len(rtl_obs)} vs exp={len(exp_lines)}"
    for line in exp_lines:
        cyc_s, chip_s, hx = line.split()
        key = (int(cyc_s), int(chip_s))
        assert rtl_obs[key] == bytes.fromhex(hx)[::-1], f"mismatch at {key}"

    # Also independently reconstruct full integer matrices from RTL bytes and match PyTorch!
    # Organize readbacks by chronological plane groups (8 chips per plane, 3 planes per MXM)
    by_cycle = sorted(set(k[0] for k in rtl_obs))
    # Every 3 cycles (or 3 plane groups) forms one 32-col result across 8 chips
    assert len(by_cycle) % 3 == 0
    col_blocks = []
    for idx in range(0, len(by_cycle), 3):
        p0, p1, p2 = by_cycle[idx], by_cycle[idx + 1], by_cycle[idx + 2]
        out32 = np.zeros(32, dtype=np.int64)
        for lane in range(32):
            acc = 0
            for k in range(4):
                dst_chip = (4 * (lane // 16) + 1 + k) % 8
                bidx = lane % 16
                b0 = rtl_obs[(p0, dst_chip)][bidx]
                b1 = rtl_obs[(p1, dst_chip)][bidx]
                b2 = rtl_obs[(p2, dst_chip)][bidx]
                raw24 = (b2 << 16) | (b1 << 8) | b0
                if raw24 & 0x800000:
                    raw24 -= 0x1000000
                acc += raw24
            out32[lane] = acc
        col_blocks.append(out32)

    # Verify reconstructed blocks against PyTorch torch_ref for l0_qkv (4x128), l0_o (4x64), l0_ff_head (4x128)
    # In dual_mxm mode each tile produces 2 x 32-col blocks per user (W then E), 4 users per tile:
    #   l0_qkv (128 cols): 2 tiles x 4 users x 2 blocks = 16 blocks
    #   l0_o   (64 cols):  1 tile  x 4 users x 2 blocks = 8 blocks
    #   l0_ff  (128 cols): 2 tiles x 4 users x 2 blocks = 16 blocks
    # In single_mxm mode each tile produces 1 x 32-col block per user:
    #   l0_qkv: 4 tiles x 4 users = 16 blocks; l0_o: 2 tiles x 4 = 8; l0_ff: 4 tiles x 4 = 16
    ptr = 0
    for op_name in ("l0_qkv", "l0_o", "l0_ff_head"):
        gold = np.array(torch_ref[op_name], dtype=np.int64)
        batch, cols = gold.shape
        got = np.zeros_like(gold)
        col_tile = 64 if use_dual else 32
        for c0 in range(0, cols, col_tile):
            for u in range(batch):
                got[u, c0 : c0 + 32] = col_blocks[ptr]
                ptr += 1
                if use_dual:
                    got[u, c0 + 32 : c0 + 64] = col_blocks[ptr]
                    ptr += 1
        if not np.array_equal(got, gold):
            diff = np.abs(got - gold).max()
            raise AssertionError(f"PyTorch bit-exact mismatch on {op_name}: max_diff={diff}")

    assert ptr == len(col_blocks)
    return dict(totals=totals, stats=report["stats"], torch_ops_verified=3, bit_exact=True)


def main() -> None:
    root = Path(sys.argv[1])
    results = {}
    cases = [
        ("dual_ii2_clean", "dual_ii2", 9101, False),
        ("dual_ii2_crc", "dual_ii2", 9102, True),
        ("dual_ii1_clean", "dual_ii1", 9103, False),
        ("single_ii2_clean", "single_ii2", 9104, False),
    ]
    for label, mode_name, seed, expect_crc in cases:
        log_path, = root.glob(f"*_prog_test_{seed}/sim.log")
        results[label] = reconstruct_and_check(root / mode_name, log_path, expect_crc)
    (root / "prog_cluster.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    print("PROG_CLUSTER_OK", len(results), flush=True)


if __name__ == "__main__":
    main()
