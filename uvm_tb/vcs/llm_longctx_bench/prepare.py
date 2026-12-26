#!/usr/bin/env python3
"""Prepare 9 compiled 8-chip 144-bit VLIW Long-Context Split-KV FlashAttention binaries (L=128..8192)."""
from __future__ import annotations

import argparse
from functools import partial
import json
import os
from pathlib import Path
import sys
import numpy as np

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "uvm_tb/vcs"))

from compiler.groq_longctx_compiler import compile_splitkv_systolic_flash_attention
from compiler.groq_model_compiler import emit_cluster_binary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--wide-product", action="store_true")
    args = parser.parse_args()
    compile_pass = partial(compile_splitkv_systolic_flash_attention, wide_product=args.wide_product)
    out = args.out
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20261219)

    cases = [
        ("flash_sxm_L128", "sxm_dynamic", 128),
        ("flash_sxm_L512", "sxm_dynamic", 512),
        ("flash_sxm_L2048", "sxm_dynamic", 2048),
        ("flash_tiled_L128", "tiled_kt", 128),
        ("flash_tiled_L512", "tiled_kt", 512),
        ("flash_tiled_L1024", "tiled_kt", 1024),
        ("flash_tiled_L2048", "tiled_kt", 2048),
        ("flash_tiled_L4096", "tiled_kt", 4096),
        ("flash_tiled_L8192", "tiled_kt", 8192),
    ]

    summary = {"cases": {}}
    for tag, mode, L in cases:
        q = rng.integers(-8, 9, size=(16,), dtype=np.int8)
        k = rng.integers(-8, 9, size=(L, 16), dtype=np.int8)
        v = rng.integers(-6, 7, size=(L, 16), dtype=np.int8)
        b = compile_pass(tag, q, k, v, mode=mode)
        emit_cluster_binary(b, out / tag)
        st = b.stats
        summary["cases"][tag] = st
        print(
            f"COMPILED {tag:18s}: mode={mode:11s} L={L:4d} cyc={st['total_cycles']:5d} "
            f"cyc/tok={st['cycles_per_kv_tok']:5.3f} lat@332M={st['latency_us_at_332mhz']:5.2f}us "
            f"imem={st['max_compressed_imem_depth']:3d}/1024 comp={st['imem_compression_ratio']:6.2f}x",
            flush=True,
        )

    (out / "prepare_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
