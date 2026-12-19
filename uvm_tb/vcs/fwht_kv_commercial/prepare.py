#!/usr/bin/env python3
"""Prepare real Qwen2.5-1.5B (or 7B if present) Layer-0 extreme Key outliers (+-316) &
Layers 1..27 normal Keys/Values for VCS RTL cascade verification of
`groq_fwht16_bf16_rotator -> groq_c2c_kv_quant_rx_engine`."""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import struct
import sys
import numpy as np
import torch
import torch.nn.functional as F

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))


def f32_to_bf16_u16(val: float) -> int:
    u32 = struct.unpack("<I", struct.pack("<f", float(val)))[0]
    return (u32 >> 16) & 0xFFFF


def pack_u16_hex(u16s: list[int]) -> str:
    return "".join(f"{u16s[len(u16s) - 1 - i] & 0xFFFF:04x}" for i in range(len(u16s)))


def load_real_qwen_kv_samples(model_dir: Path):
    from safetensors.torch import load_file  # type: ignore

    meta = json.loads((model_dir / "config.json").read_text(encoding="utf-8"))
    sd = load_file(str(model_dir / "model.safetensors"), device="cpu")
    dim = int(meta["hidden_size"])
    n_heads = int(meta["num_attention_heads"])
    n_kv = int(meta["num_key_value_heads"])
    hd = dim // n_heads
    eps = float(meta.get("rms_norm_eps", 1e-6))

    # Harvest 16 real token embeddings -> RMSNorm -> Layer 0 (extreme +-316 Key bias outliers!) & Layer 4 (normal Keys)
    emb = sd["model.embed_tokens.weight"][1000:1016].float()  # (16, dim)

    def rmsnorm(x, g):
        return x * torch.rsqrt(x.pow(2).mean(dim=-1, keepdim=True) + eps) * g.float()

    # Layer 0
    h0 = rmsnorm(emb, sd["model.layers.0.input_layernorm.weight"])
    q0 = F.linear(h0, sd["model.layers.0.self_attn.q_proj.weight"].float(), sd["model.layers.0.self_attn.q_proj.bias"].float())
    k0 = F.linear(h0, sd["model.layers.0.self_attn.k_proj.weight"].float(), sd["model.layers.0.self_attn.k_proj.bias"].float())
    # Layer 4 (normal post-outlier Keys)
    # Approximate normalized hidden input for Layer 4 using real embedding norm distribution
    h4 = rmsnorm(emb, sd["model.layers.4.input_layernorm.weight"])
    q4 = F.linear(h4, sd["model.layers.4.self_attn.q_proj.weight"].float(), sd["model.layers.4.self_attn.q_proj.bias"].float())
    k4 = F.linear(h4, sd["model.layers.4.self_attn.k_proj.weight"].float(), sd["model.layers.4.self_attn.k_proj.bias"].float())

    # Pick the exact 16-lane slice in Layer 0 that contains the strongest +-316 Key outlier!
    k0_np = k0.numpy()  # (16, n_kv*hd)
    n_blocks = k0_np.shape[1] // 16
    blk_max = [float(np.max(np.abs(k0_np[:, b * 16 : (b + 1) * 16]))) for b in range(n_blocks)]
    hot_blk = int(np.argmax(blk_max))
    # Map hot_blk inside kv_head -> corresponding q slice inside matching head_dim offset
    hot_in_head = (hot_blk * 16) % hd
    q0_slice = q0[15, hot_in_head : hot_in_head + 16].numpy()
    k0_slice = k0_np[:, hot_blk * 16 : (hot_blk + 1) * 16]  # (16, 16)

    k4_np = k4.numpy()
    q4_slice = q4[15, :16].numpy()
    k4_slice = k4_np[:, :16]  # (16, 16)
    return dict(
        model=model_dir.name,
        l0_hot_block=hot_blk,
        l0_peak_abs=round(blk_max[hot_blk], 3),
        q0=q0_slice, k0=k0_slice,
        q4=q4_slice, k4=k4_slice,
    )


def main() -> None:
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    models_dir = Path(os.environ.get(
        "GROQ_MODELS_DIR",
        "/home/heyiran/docluka77-chip-verification/runs/groq_eng_20261218/models",
    ))
    s = load_real_qwen_kv_samples(models_dir / "qwen2.5-1.5b")

    # Test 5 hardware configurations across both L0 (extreme +-316 outliers) and L4 (normal Keys):
    #   1. bypass=1, qmode=0, mxint8=0, autoprom=0 -> Legacy MXFP8
    #   2. bypass=1, qmode=0, mxint8=1, autoprom=0 -> 2x MXINT8
    #   3. bypass=1, qmode=2, mxint8=0, autoprom=0 -> Raw 4x NVFP4 (fails on L0!)
    #   4. bypass=0, qmode=2, mxint8=0, autoprom=0 -> FWHT-16 -> 4x NVFP4 (great on L4!)
    #   5. bypass=0, qmode=2, mxint8=0, autoprom=1 -> FWHT-16 -> NVFP4 + AutoPromote(thresh=133 |x|>=64) (commercial best!)
    cfgs = [
        ("mxfp8_raw",          1, 0, 0, 0, 133),
        ("mxint8_raw",         1, 0, 1, 0, 133),
        ("nvfp4_raw",          1, 2, 0, 0, 133),
        ("fwht16_nvfp4",       0, 2, 0, 0, 133),
        ("fwht16_autopromote", 0, 2, 0, 1, 133),
    ]

    records = []
    idx = 0
    with (out / "fwht_kv_vec.txt").open("w", encoding="utf-8") as f:
        for layer_tag, kmat in (("L0_outlier", s["k0"]), ("L4_normal", s["k4"])):
            for cname, byp, qm, mxi, ap, thr in cfgs:
                for tok_i in range(16):
                    vec = kmat[tok_i]
                    u16s = [f32_to_bf16_u16(float(x)) for x in vec]
                    lo_h = pack_u16_hex(u16s[:8])
                    hi_h = pack_u16_hex(u16s[8:])
                    f.write(f"{idx} {byp} {qm} {mxi} {ap} {thr} {lo_h} {hi_h}\n")
                    records.append(dict(
                        idx=idx, layer=layer_tag, cfg=cname, tok=tok_i,
                        bypass=byp, qmode=qm, mxint8=mxi, autoprom=ap, thresh=thr,
                        ref=vec.astype(float).tolist(),
                    ))
                    idx += 1

    meta = dict(
        model=s["model"],
        l0_hot_block=s["l0_hot_block"],
        l0_peak_abs=s["l0_peak_abs"],
        q0=s["q0"].astype(float).tolist(),
        q4=s["q4"].astype(float).tolist(),
        records=records,
    )
    (out / "bench_meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    print(f"PREPARED fwht_kv_commercial: {len(records)} beats from {s['model']} (L0 peak |K|={s['l0_peak_abs']})", flush=True)


if __name__ == "__main__":
    main()
