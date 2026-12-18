#!/usr/bin/env python3
"""Prepare compiled 8-chip IMEM binaries & SRAM images from real Stories260K weights."""
import json
import os
from pathlib import Path
import sys
import numpy as np
import torch

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "uvm_tb/vcs"))

from compiler.groq_model_compiler import (
    GroqModelCompiler,
    LinearOpSpec,
    compile_transformer_ffn_block,
    emit_cluster_binary,
)
from stories_head.vectors import read_assets
from stories_layer.reference import fixed, norm, quant, rnd


def main() -> None:
    out = Path(sys.argv[1])
    model_dir = Path(os.environ["STORIES_MODEL"])
    m, tok = read_assets(model_dir)

    # Real Stories260K prompt activations through Layer 0 RMSNorm -> INT8 quantized
    prompts = (
        "Once upon a time, there was a little girl named Lily.",
        "One day a boy called Tom went to the park.",
        "Alice ran into the forest and saw a tall tree.",
        "Ben opened the small blue door beside the house.",
    )
    ids = [([tok.bos_id()] + tok.encode(p))[1] for p in prompts]
    x_fp = m["emb"][ids]  # (4, 64)
    x_fx = fixed(x_fp)
    h_fx = norm(x_fx, fixed(m["att"][0]))
    peak = np.maximum(1, np.abs(h_fx).max(1, keepdims=True))
    act_qkv = rnd(h_fx * 127, peak).astype(np.int8)  # (4, 64)

    # Real Stories260K Layer 0 weights: QKV (128x64), O (64x64), Gate+Up (344x64)
    w_qkv, _ = quant(torch.cat([m[k][0] for k in ("q", "k", "v")]))
    w_o, _ = quant(m["o"][0])
    w_ff, _ = quant(torch.cat([m[k][0] for k in ("gate", "up")]))

    # Independent PyTorch reference integer matmuls
    ref_torch = {}
    for name, w_np, a_np in (
        ("l0_qkv", w_qkv, act_qkv),
        ("l0_o", w_o, act_qkv),
        ("l0_ff_head", w_ff[:128], act_qkv),
    ):
        wt = torch.tensor(w_np, dtype=torch.int64)
        at = torch.tensor(a_np, dtype=torch.int64)
        ref_torch[name] = (at @ wt.T).tolist()

    ops = [
        LinearOpSpec("l0_qkv", w_qkv.astype(np.int8), act_qkv, reuse_prev_act=False),
        LinearOpSpec("l0_o", w_o.astype(np.int8), act_qkv, reuse_prev_act=True),
        LinearOpSpec("l0_ff_head", w_ff[:128].astype(np.int8), act_qkv, reuse_prev_act=True),
    ]

    summary = {"torch_ref_sha": {}, "modes": {}}
    for mode_name, ii_planes, dual_mxm in (
        ("dual_ii2", 2, True),
        ("dual_ii1", 1, True),
        ("single_ii2", 2, False),
    ):
        comp = GroqModelCompiler(ii_planes=ii_planes, expected_flight=4, use_dual_mxm=dual_mxm)
        binary = comp.compile_linear_sequence(f"stories260k_{mode_name}", ops)
        sub = out / mode_name
        emit_cluster_binary(binary, sub)
        (sub / "torch_ref.json").write_text(json.dumps(ref_torch, indent=2) + "\n", encoding="utf-8")
        summary["modes"][mode_name] = binary.stats
        print(
            f"COMPILED {mode_name}: tiles={binary.stats['tiles']} cycles={binary.stats['total_cycles']} "
            f"imem_max={binary.stats['max_compressed_imem_depth']} ratio={binary.stats['nop_delay_compression_ratio']}x "
            f"dual_mem={binary.stats['dual_bank_mem_ops']} commits={binary.stats['expected_commit_events']}",
            flush=True,
        )

    # 4. Full Programmable 8-Slice Transformer SwiGLU FFN + Cross-Chip NIM AllReduce + Residual Block
    w_gate_real, _ = quant(m["gate"][0])
    w_up_real, _ = quant(m["up"][0])
    w_down_real, _ = quant(m["down"][0])
    x_res_real = np.clip(rnd(x_fx[:, :32] * 127, np.maximum(1, np.abs(x_fx[:, :32]).max(1, keepdims=True))), -128, 127).astype(np.int8)
    ffn_bin = compile_transformer_ffn_block(
        name="stories260k_l0_ffn_swiglu_hwloop",
        w_gate=w_gate_real[:32, :64].astype(np.int8),
        w_up=w_up_real[:32, :64].astype(np.int8),
        w_down=w_down_real[:32, :32].astype(np.int8),
        x_in=act_qkv[:2],
        x_res=x_res_real[:2],
        quant_shift=5,
    )
    emit_cluster_binary(ffn_bin, out / "ffn_swiglu_hwloop")
    summary["modes"]["ffn_swiglu_hwloop"] = ffn_bin.stats
    print(
        f"COMPILED ffn_swiglu_hwloop: cycles={ffn_bin.stats['total_cycles']} "
        f"imem_max={ffn_bin.stats['max_compressed_imem_depth']} hw_loops={ffn_bin.stats['hw_loops_emitted']} "
        f"ratio={ffn_bin.stats['imem_compression_ratio']}x commits={ffn_bin.stats['expected_commit_events']}",
        flush=True,
    )

    (out / "prepare_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
