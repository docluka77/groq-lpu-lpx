#!/usr/bin/env python3
"""Prepare 7 compiled 8-chip 144-bit VLIW modern LLM operators using real Stories260K weights."""
import json
import os
from pathlib import Path
import sys
import numpy as np
import torch

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "uvm_tb/vcs"))

from compiler.groq_llm_ops import (
    compile_collective_allreduce_allgather_8chip,
    compile_gqa_flash_attention_16tok,
    compile_layernorm_geglu_block,
    compile_moe_top2_ffn,
    compile_sxm_transpose_kt_attn,
)
from compiler.groq_model_compiler import (
    GroqModelCompiler,
    LinearOpSpec,
    emit_cluster_binary,
)
from stories_head.vectors import read_assets
from stories_layer.reference import fixed, norm, quant, rnd


def main() -> None:
    out = Path(sys.argv[1])
    model_dir = Path(os.environ["STORIES_MODEL"])
    m, tok = read_assets(model_dir)

    prompts = (
        "Once upon a time, there was a little girl named Lily.",
        "One day a boy called Tom went to the park.",
        "Alice ran into the forest and saw a tall tree.",
        "Ben opened the small blue door beside the house.",
        "The cat sat on the warm rug by the window.",
        "Sam found a shiny red rock near the river.",
        "Mia loved to draw happy birds in her notebook.",
        "Max helped his mom bake sweet cookies for tea.",
    )
    ids = [([tok.bos_id()] + tok.encode(p))[1] for p in prompts]
    x_fp = m["emb"][ids]  # (8, 64)
    x_fx = fixed(x_fp)
    h_fx = norm(x_fx, fixed(m["att"][0]))
    peak = np.maximum(1, np.abs(h_fx).max(1, keepdims=True))
    act_b8 = rnd(h_fx * 127, peak).astype(np.int8)  # (8, 64)

    w_qkv, _ = quant(torch.cat([m[k][0] for k in ("q", "k", "v")]))  # (128, 64)
    w_o, _ = quant(m["o"][0])                                        # (64, 64)
    w_gate0, _ = quant(m["gate"][0])                                 # (172, 64)
    w_up0, _ = quant(m["up"][0])                                     # (172, 64)
    w_down0, _ = quant(m["down"][0])                                 # (64, 172)
    w_gate1, _ = quant(m["gate"][1])                                 # Layer 1 as Expert B!
    w_up1, _ = quant(m["up"][1])
    w_ff, _ = quant(torch.cat([m[k][0] for k in ("gate", "up")]))

    summary = {"operators": {}}

    # 1. Prefill Multi-Token GEMM (B=8 tokens) vs Decode Single-Token GEMM (B=1)
    for tag, act_mat in (("prefill_gemm_b8", act_b8), ("decode_gemm_b1", act_b8[:1])):
        ops = [
            LinearOpSpec("l0_qkv", w_qkv.astype(np.int8), act_mat, reuse_prev_act=False),
            LinearOpSpec("l0_o", w_o.astype(np.int8), act_mat, reuse_prev_act=True),
            LinearOpSpec("l0_ff_head", w_ff[:128].astype(np.int8), act_mat, reuse_prev_act=True),
        ]
        comp = GroqModelCompiler(ii_planes=1, expected_flight=4, use_dual_mxm=True)
        b = comp.compile_linear_sequence(tag, ops)
        emit_cluster_binary(b, out / tag)
        # Exact MAC count: (128*64 + 64*64 + 128*64) * B = 20,480 * B MACs = 40,960 * B OPS
        batch_sz = int(act_mat.shape[0])
        total_ops = 40960 * batch_sz
        b.stats["batch"] = batch_sz
        b.stats["total_int8_ops"] = total_ops
        b.stats["cycles_per_token"] = round(b.stats["total_cycles"] / batch_sz, 2)
        b.stats["gops_at_332mhz"] = round(total_ops * 0.332 / b.stats["total_cycles"], 2)
        summary["operators"][tag] = b.stats
        print(
            f"COMPILED {tag}: B={batch_sz} cycles={b.stats['total_cycles']} cyc/tok={b.stats['cycles_per_token']} "
            f"imem={b.stats['max_compressed_imem_depth']} gops@332MHz={b.stats['gops_at_332mhz']}",
            flush=True,
        )

    # 2. GQA (2:1) + 16-Token Flash-Style Tiled Online-Softmax Causal Attention
    rng = np.random.default_rng(20261219)
    q_heads = np.clip(act_b8[:2, :16] // 16, -6, 6).astype(np.int8)
    k_cache16 = rng.integers(-4, 5, size=(16, 16), dtype=np.int8)
    v_cache16 = rng.integers(-4, 5, size=(16, 16), dtype=np.int8)
    b_gqa = compile_gqa_flash_attention_16tok("gqa_flash_attn_16tok", q_heads, k_cache16, v_cache16)
    emit_cluster_binary(b_gqa, out / "gqa_flash_attn_16tok")
    summary["operators"]["gqa_flash_attn_16tok"] = b_gqa.stats
    print(f"COMPILED gqa_flash_attn_16tok: cycles={b_gqa.stats['total_cycles']} imem={b_gqa.stats['max_compressed_imem_depth']}", flush=True)

    # 3. MoE Top-2 Router Softmax + 8-Chip Parallel Dual-Expert SwiGLU FFN
    x_moe = np.clip(act_b8[0] // 8, -10, 10).astype(np.int8)
    w_router = w_o[:16, :16].astype(np.int8)
    b_moe = compile_moe_top2_ffn(
        "moe_top2_ffn",
        x_in=x_moe,
        w_router=w_router,
        w_gate_a=w_gate0[:16, :64].astype(np.int8),
        w_up_a=w_up0[:16, :64].astype(np.int8),
        w_gate_b=w_gate1[:16, :64].astype(np.int8),
        w_up_b=w_up1[:16, :64].astype(np.int8),
        quant_shift=5,
    )
    emit_cluster_binary(b_moe, out / "moe_top2_ffn")
    summary["operators"]["moe_top2_ffn"] = b_moe.stats
    print(f"COMPILED moe_top2_ffn: cycles={b_moe.stats['total_cycles']} imem={b_moe.stats['max_compressed_imem_depth']} loops={b_moe.stats['hw_loops_emitted']}", flush=True)

    # 4. Full Hardware LayerNorm + GeGLU FFN + Residual
    x_ln = np.clip(act_b8[1] // 8, -10, 10).astype(np.int8)
    ln_gamma = np.ones(64, dtype=np.int8)
    ln_beta = np.array([(i % 5) - 2 for i in range(64)], dtype=np.int8)
    b_ln = compile_layernorm_geglu_block(
        "layernorm_geglu_block",
        x_raw=x_ln,
        ln_gamma=ln_gamma,
        ln_beta=ln_beta,
        w_gate=w_gate0[:16, :64].astype(np.int8),
        w_up=w_up0[:16, :64].astype(np.int8),
        w_down=w_down0[:16, :16].astype(np.int8),
        quant_shift=5,
    )
    emit_cluster_binary(b_ln, out / "layernorm_geglu_block")
    summary["operators"]["layernorm_geglu_block"] = b_ln.stats
    print(f"COMPILED layernorm_geglu_block: cycles={b_ln.stats['total_cycles']} imem={b_ln.stats['max_compressed_imem_depth']} loops={b_ln.stats['hw_loops_emitted']}", flush=True)

    # 5. SXM 16x16 Hardware Matrix Transpose (K -> K^T) -> MXM 4x16 Attention Score Matrix
    q_mat4 = np.clip(act_b8[:4, :16] // 4, -24, 24).astype(np.int8)
    k_mat16 = rng.integers(-16, 17, size=(16, 16), dtype=np.int8)
    b_sxm = compile_sxm_transpose_kt_attn("sxm_transpose_kt_attn", q_mat4, k_mat16, quant_shift=4)
    emit_cluster_binary(b_sxm, out / "sxm_transpose_kt_attn")
    summary["operators"]["sxm_transpose_kt_attn"] = b_sxm.stats
    print(f"COMPILED sxm_transpose_kt_attn: cycles={b_sxm.stats['total_cycles']} imem={b_sxm.stats['max_compressed_imem_depth']}", flush=True)

    # 6. 8-Chip Dragonfly Collective Benchmark: 3-Stage Tree AllReduce-Sum + 8-Chip AllGather
    shards8 = rng.integers(-12, 13, size=(8, 16), dtype=np.int8)
    b_col = compile_collective_allreduce_allgather_8chip("collective_8chip", shards8)
    emit_cluster_binary(b_col, out / "collective_8chip")
    # Bandwidth calc @ 332.0 MHz: 8-chip AllGather wave moves 8 x 16B = 128B in 1 cycle inject (14c E2E)
    b_col.stats["allreduce_ns_at_332mhz"] = round(28 / 0.332, 2)
    b_col.stats["allgather_peak_gbps_at_332mhz"] = round(128 * 0.332, 2)
    summary["operators"]["collective_8chip"] = b_col.stats
    print(f"COMPILED collective_8chip: cycles={b_col.stats['total_cycles']} ar_ns@332MHz={b_col.stats['allreduce_ns_at_332mhz']}", flush=True)

    (out / "prepare_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
