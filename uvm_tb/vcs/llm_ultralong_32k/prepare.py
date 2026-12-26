#!/usr/bin/env python3
"""Prepare Commercial Ultra-Long Context 8-Chip Split-KV FlashAttention VLIW binaries:
  - flash_sxm_L8192      : L =  8,192 live SXM 16x16 transpose (single-bank resident)
  - flash_tiled_L16384   : L = 16,384 100% On-Chip Resident (Dual-Bank Bank 3 + Bank 0, zero off-chip reload!)
  - flash_32k_pass0      : L = 32,768 Pass 0 (tokens 0..16,383, Dual-Bank Resident)
  - flash_32k_pass1_merge: L = 32,768 Pass 1 (tokens 16,384..32,767 + Hardware Stage-4 Cross-Pass Online-Softmax Merge)
"""
from __future__ import annotations

import argparse
from functools import partial
import json
from pathlib import Path
import sys
import numpy as np

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "uvm_tb/vcs"))

from compiler.groq_longctx_compiler import compile_splitkv_systolic_flash_attention
from compiler.groq_model_compiler import emit_cluster_binary


def _fp64_attn_cos(q: np.ndarray, k: np.ndarray, v: np.ndarray, hw_o: np.ndarray, q_sh: int = 4) -> float:
    qf = q.astype(np.float64)
    kf = k.astype(np.float64)
    vf = v.astype(np.float64)
    sc = (kf @ qf) / (2.0 ** q_sh)
    sc -= np.max(sc)
    w = np.exp(sc / 16.0)
    w /= np.sum(w)
    ref_o = w @ vf
    est = hw_o.astype(np.float64)
    den = float(np.linalg.norm(ref_o) * np.linalg.norm(est))
    return float(np.dot(ref_o, est) / max(1e-12, den))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--wide-product", action="store_true")
    args = parser.parse_args()
    compile_pass = partial(compile_splitkv_systolic_flash_attention, wide_product=args.wide_product)
    out = args.out
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20261220)
    summary = {"cases": {}}

    # 1. L = 8,192 SXM Dynamic Transpose (8 chips x 1,024 rows)
    q8 = rng.integers(-8, 9, size=(16,), dtype=np.int8)
    k8 = rng.integers(-8, 9, size=(8192, 16), dtype=np.int8)
    v8 = rng.integers(-6, 7, size=(8192, 16), dtype=np.int8)
    b_sxm8k = compile_pass("flash_sxm_L8192", q8, k8, v8, mode="sxm_dynamic")
    emit_cluster_binary(b_sxm8k, out / "flash_sxm_L8192")
    summary["cases"]["flash_sxm_L8192"] = b_sxm8k.stats

    # 2. L = 16,384 100% On-Chip Dual-Bank Resident (8 chips x 2,048 rows across Bank 3 + Bank 0!)
    q16 = rng.integers(-8, 9, size=(16,), dtype=np.int8)
    k16 = rng.integers(-8, 9, size=(16384, 16), dtype=np.int8)
    v16 = rng.integers(-6, 7, size=(16384, 16), dtype=np.int8)
    b_16k = compile_pass("flash_tiled_L16384", q16, k16, v16, mode="tiled_kt")
    emit_cluster_binary(b_16k, out / "flash_tiled_L16384")
    summary["cases"]["flash_tiled_L16384"] = b_16k.stats

    # 3. L = 32,768 True 2-Pass DMA-Paged Multi-Overlay FlashAttention (Pass 0 -> Hardware Cross-Pass Merge in Pass 1!)
    q32 = rng.integers(-8, 9, size=(16,), dtype=np.int8)
    k32 = rng.integers(-8, 9, size=(32768, 16), dtype=np.int8)
    v32 = rng.integers(-6, 7, size=(32768, 16), dtype=np.int8)
    # Plant a distinct high-affinity "needle" token at position 28,000 (inside Pass 1) and position 4,000 (inside Pass 0)
    k32[4000] = np.clip(q32.astype(np.int32), -8, 8).astype(np.int8)
    v32[4000] = np.array([12, -10, 14, -8, 11, -9, 13, -7, 10, -12, 9, -11, 15, -6, 8, -14], dtype=np.int8)
    k32[28000] = np.clip(q32.astype(np.int32) * 2, -16, 16).astype(np.int8)
    v32[28000] = np.array([24, 18, -22, 16, -20, 26, -14, 19, -25, 17, 21, -18, 23, -15, 20, -24], dtype=np.int8)

    b_32k_p0 = compile_pass(
        "flash_32k_pass0", q32, k32[:16384], v32[:16384], mode="tiled_kt"
    )
    emit_cluster_binary(b_32k_p0, out / "flash_32k_pass0")
    m_p0 = np.array(b_32k_p0.stats["final_global_max"], dtype=np.int8)
    o_p0 = np.array(b_32k_p0.stats["final_global_out"], dtype=np.int8)

    b_32k_p1 = compile_pass(
        "flash_32k_pass1_merge", q32, k32[16384:], v32[16384:], mode="tiled_kt",
        prev_pass_state=(m_p0, o_p0),
    )
    emit_cluster_binary(b_32k_p1, out / "flash_32k_pass1_merge")

    o_32k = np.array(b_32k_p1.stats["final_global_out"], dtype=np.int8)
    cos_32k = _fp64_attn_cos(q32, k32, v32, o_32k)
    summary["cases"]["flash_32k_pass0"] = b_32k_p0.stats
    summary["cases"]["flash_32k_pass1_merge"] = b_32k_p1.stats
    summary["combined_32k"] = {
        "context_len": 32768,
        "passes": 2,
        "total_compute_cycles": int(b_32k_p0.stats["total_cycles"] + b_32k_p1.stats["total_cycles"]),
        "cycles_per_kv_tok": round((b_32k_p0.stats["total_cycles"] + b_32k_p1.stats["total_cycles"]) / 32768.0, 3),
        "compute_latency_us_at_332mhz": round((b_32k_p0.stats["total_cycles"] + b_32k_p1.stats["total_cycles"]) / 332.0, 2),
        "max_imem_depth_pass0": int(b_32k_p0.stats["max_compressed_imem_depth"]),
        "max_imem_depth_pass1": int(b_32k_p1.stats["max_compressed_imem_depth"]),
        "needle_32k_fp64_cosine": round(cos_32k, 6),
    }

    for tag, st in summary["cases"].items():
        print(
            f"COMPILED {tag:22s}: L={st['context_len']:5d} banks={st['sram_banks_used']} cyc={st['total_cycles']:5d} "
            f"cyc/tok={st['cycles_per_kv_tok']:5.3f} lat@332M={st['latency_us_at_332mhz']:6.2f}us "
            f"imem={st['max_compressed_imem_depth']:3d}/1024 comp={st['imem_compression_ratio']:6.2f}x",
            flush=True,
        )
    print(f"COMBINED L=32,768 2-Pass: {json.dumps(summary['combined_32k'])}", flush=True)
    (out / "prepare_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
