#!/usr/bin/env python3
"""
Prepare real Stories260K FP32 weights, intermediate hidden states, KV-Cache matrices,
and Vocab Top-16 logits to benchmark 8 Groq 3 LPX hardware engines on VCS RTL:
  - Track 1 (MXM Multi-Precision): INT8, FP8 E4M3, W16A16 Q8.8 (groq_mxm_slice)
  - Track 2 (Microscaling Dot): INT8_SYM, MXFP8_E4M3, MXFP8_E5M2, NVFP4_E2M1,
    W4A8_MIXED, NVFP4_E4M3_SCALE (groq_mxfp8_nvfp4_dot_engine)
  - Track 3 (KV-Cache Disagg Quant): BF16->MXFP8, FP16->MXFP8, BF16->NVFP4
    (groq_c2c_kv_quant_rx_engine)
  - Track 4 (Sampler & Speculative Tree): Greedy Bitonic, Top-K/Top-P Nucleus,
    8-Node Medusa/EAGLE-2 Tree Verification (groq_spec_decode_tree_sampler)
"""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import struct
import sys
import numpy as np
import torch

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
sys.path.insert(0, str(REPO / "uvm_tb/vcs"))

from stories_head.vectors import read_assets


# ---- Exact IEEE / OCP FP8 E4M3, FP8 E5M2, NVFP4 E2M1, BF16, FP16 encoders ----
def f32_to_e4m3_byte(val: float) -> int:
    if val == 0.0:
        return 0
    sign = 1 if val < 0 else 0
    a = abs(val)
    if a >= 448.0:
        return (sign << 7) | 0x7E
    # Nearest representable E4M3 (bias=7, exp 0..15, 0x7F reserved NaN)
    best_code, best_err = 0, float("inf")
    for code in range(0, 127):
        e = (code >> 3) & 0xF
        m = code & 0x7
        if e == 0:
            v = (m / 8.0) * (2.0 ** -6)
        else:
            v = (1.0 + m / 8.0) * (2.0 ** (e - 7))
        err = abs(a - v)
        if err < best_err:
            best_err = err
            best_code = code
    return (sign << 7) | best_code


def f32_to_e5m2_byte(val: float) -> int:
    if val == 0.0:
        return 0
    sign = 1 if val < 0 else 0
    a = abs(val)
    if a >= 57344.0:
        return (sign << 7) | 0x7B
    best_code, best_err = 0, float("inf")
    for e in range(0, 31):
        for m in range(0, 4):
            v = (m / 4.0) * (2.0 ** -14) if e == 0 else (1.0 + m / 4.0) * (2.0 ** (e - 15))
            err = abs(a - v)
            if err < best_err:
                best_err = err
                best_code = (e << 2) | m
    return (sign << 7) | best_code


_NVFP4_MAGS = [0.0, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0]


def f32_to_nvfp4_nib(val: float) -> int:
    if val == 0.0:
        return 0
    sign = 1 if val < 0 else 0
    a = abs(val)
    best_i = min(range(8), key=lambda i: abs(a - _NVFP4_MAGS[i]))
    return (sign << 3) | best_i


def encode_e8m0_block(vec: np.ndarray, max_rep: float) -> tuple[int, float]:
    amax = float(np.max(np.abs(vec)))
    if amax < 1e-12:
        return 0, 0.0
    exp = math.ceil(math.log2(amax / max_rep))
    exp = max(-126, min(127, exp))
    return exp + 127, 2.0 ** exp


def encode_e4m3_scale_block(vec: np.ndarray, max_rep: float = 6.0) -> tuple[int, float]:
    amax = float(np.max(np.abs(vec)))
    if amax < 1e-12:
        return 0, 0.0
    target = amax / max_rep
    # Positive normal E4M3 scale (exp4 in 1..14, mant3 in 0..7)
    best_byte, best_val, best_err = 0x08, 2.0 ** -6, float("inf")
    for e in range(1, 15):
        for m in range(8):
            sv = (1.0 + m / 8.0) * (2.0 ** (e - 7))
            if sv >= target * 0.96:
                err = abs(sv - target)
                if err < best_err:
                    best_err = err
                    best_byte = (e << 3) | m
                    best_val = sv
    if best_err == float("inf"):
        best_byte = 0x76
        best_val = (1.0 + 6 / 8.0) * (2.0 ** 7)
    return best_byte, best_val


def pack_bytes_hex(bs: list[int]) -> str:
    # Lane 0 is LSB [7:0] -> big-endian hex string puts lane 15 first
    return "".join(f"{bs[len(bs) - 1 - i] & 0xFF:02x}" for i in range(len(bs)))


def pack_nibbles_hex(nibs: list[int]) -> str:
    assert len(nibs) == 32
    bs = [((nibs[2 * i + 1] & 0xF) << 4) | (nibs[2 * i] & 0xF) for i in range(16)]
    return pack_bytes_hex(bs)


def f32_to_bf16_u16(val: float) -> int:
    u32 = struct.unpack("<I", struct.pack("<f", float(val)))[0]
    return (u32 >> 16) & 0xFFFF


def f32_to_fp16_u16(val: float) -> int:
    return int(np.float16(val).view(np.uint16))


def pack_u16_hex(u16s: list[int]) -> str:
    return "".join(f"{u16s[len(u16s) - 1 - i] & 0xFFFF:04x}" for i in range(len(u16s)))


def collect_real_llm_tensors(model_dir: Path):
    """Run real Stories260K FP32 PyTorch forward pass to harvest genuine activations, weights, K/V, and logits."""
    w, tok = read_assets(model_dir)
    m = {
        "tok_emb": w["emb"].numpy().astype(np.float32),
        "rms_att": w["att"].numpy().astype(np.float32),
        "wq": w["q"].numpy().astype(np.float32),
        "wk": w["k"].numpy().astype(np.float32),
        "wv": w["v"].numpy().astype(np.float32),
        "wo": w["o"].numpy().astype(np.float32),
        "rms_ffn": w["ff"].numpy().astype(np.float32),
        "w1": w["gate"].numpy().astype(np.float32),
        "w2": w["down"].numpy().astype(np.float32),
        "w3": w["up"].numpy().astype(np.float32),
        "rms_final": w["norm"].numpy().astype(np.float32),
        "wcls": w["emb"].numpy().astype(np.float32),
    }
    prompt = "Once upon a time, there was a little girl named Lily. She loved to play outside in the park."
    toks = ([tok.bos_id()] + tok.encode(prompt))[:20]

    n_layers, dim, kv_dim, n_heads, n_kv_heads, head_dim = 5, 64, 32, 8, 4, 8
    k_caches = np.zeros((n_layers, 32, kv_dim), dtype=np.float32)
    v_caches = np.zeros((n_layers, 32, kv_dim), dtype=np.float32)
    hidden_samples = []
    logits_samples = []

    for pos, tid in enumerate(toks):
        x = m["tok_emb"][tid].copy()
        for l in range(n_layers):
            rms = np.sqrt(np.mean(x * x) + 1e-5)
            xb = (x / rms) * m["rms_att"][l]
            if pos < 8 and l == 0:
                hidden_samples.append(xb.copy())
            q = m["wq"][l] @ xb
            k = m["wk"][l] @ xb
            v = m["wv"][l] @ xb
            k_caches[l, pos] = k
            v_caches[l, pos] = v
            att = np.zeros(dim, dtype=np.float32)
            for h in range(n_heads):
                kh = h // (n_heads // n_kv_heads)
                qh = q[h * head_dim : (h + 1) * head_dim]
                ks = k_caches[l, : pos + 1, kh * head_dim : (kh + 1) * head_dim]
                vs = v_caches[l, : pos + 1, kh * head_dim : (kh + 1) * head_dim]
                sc = (ks @ qh) / math.sqrt(head_dim)
                sc -= np.max(sc)
                pr = np.exp(sc)
                pr /= np.sum(pr)
                att[h * head_dim : (h + 1) * head_dim] = pr @ vs
            x = x + m["wo"][l] @ att
            rms2 = np.sqrt(np.mean(x * x) + 1e-5)
            xb2 = (x / rms2) * m["rms_ffn"][l]
            g = m["w1"][l] @ xb2
            u = m["w3"][l] @ xb2
            silu_g = g / (1.0 + np.exp(-np.clip(g, -20.0, 20.0)))
            x = x + m["w2"][l] @ (silu_g * u)
        rms_f = np.sqrt(np.mean(x * x) + 1e-5)
        xf = (x / rms_f) * m["rms_final"]
        logits_samples.append((m["wcls"] @ xf).astype(np.float32))

    return m, np.stack(hidden_samples), k_caches, v_caches, np.stack(logits_samples)


def main() -> None:
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    model_dir = Path(os.environ["STORIES_MODEL"])
    m, hiddens, k_caches, v_caches, logits_all = collect_real_llm_tensors(model_dir)
    meta = {}

    # -------------------------------------------------------------------------
    # Track 1: groq_mxm_slice Multi-Precision (INT8, FP8 E4M3, W16A16 Q8.8)
    # -------------------------------------------------------------------------
    # Use real Layer 0 Q, K, V, O, Gate, Up weight 16x16 tiles x 8 real prompt tokens
    mxm_tiles = [
        ("l0_wq", m["wq"][0][:16, :16]),
        ("l0_wk", m["wk"][0][:16, :16]),
        ("l0_wv", m["wv"][0][:16, :16]),
        ("l0_wo", m["wo"][0][:16, :16]),
        ("l0_w1", m["w1"][0][:16, :16]),
        ("l0_w3", m["w3"][0][:16, :16]),
    ]
    mxm_meta = []
    with (out / "mxm_multiprec_vec.txt").open("w", encoding="utf-8") as f:
        for tname, w_fp in mxm_tiles:
            w_t = w_fp.T.astype(np.float32)  # (16 rows, 16 cols): y = a @ w_t = w_fp @ a
            # Mode 0: INT8 symmetric
            sw = max(1e-6, float(np.max(np.abs(w_t))) / 127.0)
            w_i8 = np.clip(np.round(w_t / sw), -127, 127).astype(np.int8)
            # Mode 1: FP8 E4M3 (scale weights to moderate E4M3 range [0..8] for zero underflow)
            sf_w = max(1e-6, float(np.max(np.abs(w_t))) / 8.0)
            w_fp8 = [[f32_to_e4m3_byte(float(w_t[r, c] / sf_w)) for c in range(16)] for r in range(16)]
            # Mode 3: W16A16 Q8.8 (8-lane: rows 0..7 x cols 0..15; 2 bytes per element)
            w_fp8_rows = [pack_bytes_hex(w_fp8[r]) for r in range(16)]
            w_i8_rows = [pack_bytes_hex([int(w_i8[r, c]) & 0xFF for c in range(16)]) for r in range(16)]
            sq_w = max(1e-6, float(np.max(np.abs(w_t[:8, :]))) / 64.0)
            w_q16 = np.clip(np.round((w_t[:8, :] / sq_w) * 256.0), -32767, 32767).astype(np.int16)
            w_q16_rows = []
            for k in range(8):
                lo = [int(w_q16[k, c]) & 0xFF for c in range(16)]
                hi = [(int(w_q16[k, c]) >> 8) & 0xFF for c in range(16)]
                w_q16_rows.append(pack_bytes_hex(lo))
                w_q16_rows.append(pack_bytes_hex(hi))

            for mode_id, prec_code, w_rows, w_scale in (
                ("INT8", 0, w_i8_rows, sw),
                ("FP8_E4M3", 1, w_fp8_rows, sf_w),
                ("W16A16_Q88", 3, w_q16_rows, sq_w),
            ):
                # Emit 16 weight load lines: W <prec> <row> <hex>
                for r in range(16):
                    f.write(f"W {prec_code} {r} {w_rows[r]}\n")
                # Emit 8 real activation vectors (with 25% real ReLU-style sparsity on half for zero-skip telemetry)
                for tok_i in range(8):
                    a_fp = hiddens[tok_i, :16].astype(np.float32).copy()
                    if tok_i >= 4:
                        a_fp[a_fp < 0.0] = 0.0  # Real ReLU/gated sparsity test for zero-skip hardware!
                    if mode_id == "INT8":
                        sa = max(1e-6, float(np.max(np.abs(a_fp))) / 127.0)
                        a_q = np.clip(np.round(a_fp / sa), -127, 127).astype(np.int8)
                        a_hex = pack_bytes_hex([int(x) & 0xFF for x in a_q])
                        fp32_ref = (a_fp @ w_t).tolist()
                        deq_factor = sa * w_scale
                    elif mode_id == "FP8_E4M3":
                        sa = max(1e-6, float(np.max(np.abs(a_fp))) / 8.0)
                        a_hex = pack_bytes_hex([f32_to_e4m3_byte(float(x / sa)) for x in a_fp])
                        fp32_ref = (a_fp @ w_t).tolist()
                        deq_factor = (sa * w_scale) / 1024.0
                    else:
                        a8 = a_fp[:8]
                        sa = max(1e-6, float(np.max(np.abs(a8))) / 64.0)
                        a_q16 = np.clip(np.round((a8 / sa) * 256.0), -32767, 32767).astype(np.int16)
                        bs = []
                        for v in a_q16:
                            bs.append(int(v) & 0xFF)
                            bs.append((int(v) >> 8) & 0xFF)
                        a_hex = pack_bytes_hex(bs)
                        fp32_ref = (a8 @ w_t[:8, :]).tolist()
                        deq_factor = (sa * w_scale) / 256.0
                    f.write(f"A {prec_code} {a_hex}\n")
                    mxm_meta.append(dict(tile=tname, mode=mode_id, tok=tok_i, sparse=(tok_i >= 4), deq=deq_factor, ref=fp32_ref))
    meta["mxm"] = mxm_meta

    # -------------------------------------------------------------------------
    # Track 2: groq_mxfp8_nvfp4_dot_engine — ALL 6 Hardware Modes on Real LLM Blocks
    # -------------------------------------------------------------------------
    dot_meta = []
    # Build 128 real 32-element (act, wt) pairs from Stories260K layers 0..4
    dot_pairs = []
    for l in range(5):
        for k_mat in ("wq", "wo", "w1", "w3"):
            wmat = m[k_mat][l]
            for row_i in range(0, min(wmat.shape[0], 32), 5):
                if len(dot_pairs) >= 128:
                    break
                a_src = hiddens[len(dot_pairs) % 8]
                # Use 32-dim slice (two 16-lane blocks for 8b modes, single 32-sublane beat for NVFP4!)
                a32 = a_src[:32].astype(np.float32).copy()
                w32 = wmat[row_i, :32].astype(np.float32).copy()
                dot_pairs.append((f"L{l}_{k_mat}_r{row_i}", a32, w32))

    with (out / "dot_microscale_vec.txt").open("w", encoding="utf-8") as f:
        for mode_name, mode_id in (
            ("INT8_SYM", 0),
            ("MXFP8_E4M3", 1),
            ("MXFP8_E5M2", 2),
            ("NVFP4_E2M1", 3),
            ("W4A8_MIXED", 4),
            ("NVFP4_E4M3_SCALE", 5),
        ):
            for pname, a32, w32 in dot_pairs:
                ref_dot = float(np.dot(a32, w32))
                if mode_id in (3, 5):  # 32 sub-lanes in 1 beat!
                    if mode_id == 3:
                        as_b, as_v = encode_e8m0_block(a32, 6.0)
                        ws_b, ws_v = encode_e8m0_block(w32, 6.0)
                    else:
                        as_b, as_v = encode_e4m3_scale_block(a32, 6.0)
                        ws_b, ws_v = encode_e4m3_scale_block(w32, 6.0)
                    a_nibs = [f32_to_nvfp4_nib(float(x / as_v)) if as_v > 0 else 0 for x in a32]
                    w_nibs = [f32_to_nvfp4_nib(float(x / ws_v)) if ws_v > 0 else 0 for x in w32]
                    f.write(f"D {mode_id} {as_b:02x} {ws_b:02x} {pack_nibbles_hex(a_nibs)} {pack_nibbles_hex(w_nibs)}\n")
                    dot_meta.append(dict(mode=mode_name, name=pname, beats=1, ref=ref_dot, div=4.0))
                else:  # 2 x 16-lane beats summed into real 32-dim dot product
                    for half in range(2):
                        ah = a32[half * 16 : (half + 1) * 16]
                        wh = w32[half * 16 : (half + 1) * 16]
                        if mode_id == 0:
                            as_b, as_v = encode_e8m0_block(ah, 127.0)
                            ws_b, ws_v = encode_e8m0_block(wh, 127.0)
                            a_bs = [int(np.clip(round(float(x / as_v)), -127, 127)) & 0xFF if as_v > 0 else 0 for x in ah]
                            w_bs = [int(np.clip(round(float(x / ws_v)), -127, 127)) & 0xFF if ws_v > 0 else 0 for x in wh]
                            div = 1.0
                        elif mode_id == 1:
                            as_b, as_v = encode_e8m0_block(ah, 8.0)
                            ws_b, ws_v = encode_e8m0_block(wh, 8.0)
                            a_bs = [f32_to_e4m3_byte(float(x / as_v)) if as_v > 0 else 0 for x in ah]
                            w_bs = [f32_to_e4m3_byte(float(x / ws_v)) if ws_v > 0 else 0 for x in wh]
                            div = 1024.0
                        elif mode_id == 2:
                            as_b, as_v = encode_e8m0_block(ah, 8.0)
                            ws_b, ws_v = encode_e8m0_block(wh, 8.0)
                            a_bs = [f32_to_e5m2_byte(float(x / as_v)) if as_v > 0 else 0 for x in ah]
                            w_bs = [f32_to_e5m2_byte(float(x / ws_v)) if ws_v > 0 else 0 for x in wh]
                            div = 1024.0
                        else:  # W4A8_MIXED: 16x E4M3 act * 16x packed E2M1 wt (lower 64b of wt_stream)
                            as_b, as_v = encode_e8m0_block(ah, 8.0)
                            ws_b, ws_v = encode_e8m0_block(wh, 6.0)
                            a_bs = [f32_to_e4m3_byte(float(x / as_v)) if as_v > 0 else 0 for x in ah]
                            w_nibs = [f32_to_nvfp4_nib(float(x / ws_v)) if ws_v > 0 else 0 for x in wh] + [0] * 16
                            w_bs = [((w_nibs[2 * i + 1] & 0xF) << 4) | (w_nibs[2 * i] & 0xF) for i in range(16)]
                            div = 2048.0
                        f.write(f"D {mode_id} {as_b:02x} {ws_b:02x} {pack_bytes_hex(a_bs)} {pack_bytes_hex(w_bs)}\n")
                        dot_meta.append(dict(mode=mode_name, name=pname, half=half, beats=2, ref=ref_dot, div=div))
    meta["dot"] = dot_meta

    # -------------------------------------------------------------------------
    # Track 3: groq_c2c_kv_quant_rx_engine — Real Stories260K K/V Compression
    # -------------------------------------------------------------------------
    kv_meta = []
    # Take 16 real tokens x 2 heads (32 real K + 32 real V = 64 16-lane vectors) from Layer 0
    kv_vecs = []
    for tok_i in range(16):
        kv_vecs.append(("K", tok_i, k_caches[0, tok_i, :16].astype(np.float32)))
        kv_vecs.append(("V", tok_i, v_caches[0, tok_i, :16].astype(np.float32)))
    # Also save 1 real query vector from pos=15 to verify reconstructed Attention Score cosine sim!
    q_ref = (m["wq"][0][:16, :] @ hiddens[7]).astype(np.float32)
    meta["kv_query_ref"] = q_ref.tolist()

    with (out / "kv_quant_vec.txt").open("w", encoding="utf-8") as f:
        for mode_name, qmode in (("BF16_TO_MXFP8", 0), ("FP16_TO_MXFP8", 1), ("BF16_TO_NVFP4", 2), ("BF16_TO_MXINT8", 4)):
            for kind, tok_i, vec16 in kv_vecs:
                if qmode == 1:
                    u16s = [f32_to_fp16_u16(float(x)) for x in vec16]
                else:
                    u16s = [f32_to_bf16_u16(float(x)) for x in vec16]
                lo_hex = pack_u16_hex(u16s[:8])
                hi_hex = pack_u16_hex(u16s[8:16])
                f.write(f"K {qmode} {tok_i} {lo_hex} {hi_hex}\n")
                kv_meta.append(dict(mode=mode_name, qmode=qmode, kind=kind, tok=tok_i, ref=vec16.tolist()))
    meta["kv"] = kv_meta

    # -------------------------------------------------------------------------
    # Track 4: groq_spec_decode_tree_sampler — Bitonic + Top-K/P + 8-Node Tree
    # -------------------------------------------------------------------------
    rng = np.random.default_rng(20261219)
    samp_meta = []
    with (out / "spec_sampler_vec.txt").open("w", encoding="utf-8") as f:
        # 4A. 20 real Stories260K Top-16 logit steps in GREEDY(0) and TOPK_TOPP(1)
        for step_i, lvec in enumerate(logits_all):
            top16_idx = np.argsort(-lvec)[:16]
            top16_vals = lvec[top16_idx]
            # Quantize to signed INT8 preserving ranking
            l_max, l_min = float(np.max(top16_vals)), float(np.min(top16_vals))
            span = max(1e-4, l_max - l_min)
            q_logits = np.clip(np.round(((top16_vals - l_min) / span) * 200.0 - 100.0), -120, 120).astype(np.int8)
            # Permute lanes randomly so Bitonic network truly sorts unsorted inputs!
            perm = rng.permutation(16)
            shuf_logits = [int(q_logits[p]) & 0xFF for p in perm]
            shuf_toks = [int(top16_idx[p]) & 0xFF for p in perm]
            # Greedy mode (0)
            f.write(f"S 0 4 4 0180 00 {pack_bytes_hex(shuf_logits)} {pack_bytes_hex(shuf_toks)}\n")
            samp_meta.append(dict(op="GREEDY", step=step_i, exp_top_tok=int(top16_idx[0]) & 0xFF, exp_top_logit=int(q_logits[0])))
            # Top-K=4, Top-P nucleus mode (1)
            rng_u = int(rng.integers(0, 256))
            f.write(f"S 1 4 4 0200 {rng_u:02x} {pack_bytes_hex(shuf_logits)} {pack_bytes_hex(shuf_toks)}\n")
            samp_meta.append(dict(op="TOPK_TOPP", step=step_i, top_k=4, rng_u=rng_u, sorted_toks=[int(x) & 0xFF for x in top16_idx]))

        # 4B. 32 Speculative Draft Trees (8-node Medusa/EAGLE-2 topology: 0->1->3->7, 0->2->5, 1->4, 2->6)
        # Parent array for nodes 0..7: [0, 0, 0, 1, 1, 2, 2, 3] (max depth = 4 -> up to 5 emitted tokens/step!)
        parents = [0, 0, 0, 1, 1, 2, 2, 3]
        p_hex = 0
        for d, p in enumerate(parents):
            p_hex |= (p & 7) << (3 * d)
        for scen_name, accept_bias in (("HIGH_ACCEPT_90", 235), ("MED_ACCEPT_65", 165), ("LOW_ACCEPT_25", 50), ("REJECT_FALLBACK", 0)):
            for trial in range(8):
                q_probs = [int(rng.integers(140, 240)) for _ in range(8)]
                if accept_bias == 0:
                    p_probs = [250] + [1] * 7
                    u_rands = [0] + [255] * 7
                else:
                    p_probs = [250] + [int(np.clip(accept_bias + int(rng.integers(-40, 41)), 1, 255)) for _ in range(7)]
                    u_rands = [0] + [int(rng.integers(0, 256)) for _ in range(7)]
                d_toks = [int(10 + d + trial * 8) & 0xFF for d in range(8)]
                bonus = (0xA0 + trial) & 0xFF
                f.write(
                    f"T {p_hex:06x} {pack_bytes_hex(q_probs)} {pack_bytes_hex(p_probs)} "
                    f"{pack_bytes_hex(u_rands)} {pack_bytes_hex(d_toks)} {bonus:02x}\n"
                )
                samp_meta.append(dict(
                    op="SPEC_TREE", scenario=scen_name, parents=parents,
                    q_probs=q_probs, p_probs=p_probs, u_rands=u_rands, d_toks=d_toks, bonus=bonus,
                ))
    meta["sampler"] = samp_meta

    (out / "bench_meta.json").write_text(json.dumps(meta), encoding="utf-8")
    print(
        f"PREPARED llm_accel_engines: mxm={len(mxm_meta)} dot={len(dot_meta)} "
        f"kv={len(kv_meta)} sampler={len(samp_meta)}",
        flush=True,
    )


if __name__ == "__main__":
    main()
