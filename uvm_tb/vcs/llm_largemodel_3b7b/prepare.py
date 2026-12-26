#!/usr/bin/env python3
"""Prepare REAL Commercial 3B & 7B Multi-Overlay Full-K-Dimension Projections for 8-Chip VCS RTL:
  - Qwen2.5-3B Layer-0 q_proj (full K = 2,048 split across 2 overlays: K[0:1024] + K[1024:2048])
  - Qwen2.5-7B Layer-0 q_proj (full K = 3,584 split across 4 overlays: K[0:1024] + [1024:2048] + [2048:3072] + [3072:3584])
The testbench checks the RTL readbacks. This generator estimates accuracy
with host-side W8A8 products and a float64 reference before simulation."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
from typing import Dict, List, Tuple
import numpy as np

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))

from compiler.groq_model_compiler import GroqModelCompiler, LinearOpSpec, emit_cluster_binary
from uvm_tb.vcs.layer0_inputs import configured_inputs


def _load_sharded_tensor(model_dir: Path, hf_key: str) -> np.ndarray:
    from safetensors import safe_open  # type: ignore

    idx_p = model_dir / "model.safetensors.index.json"
    if idx_p.is_file():
        wmap = json.loads(idx_p.read_text(encoding="utf-8"))["weight_map"]
        fpath = model_dir / wmap[hf_key]
    else:
        fpath = model_dir / "model.safetensors"
    with safe_open(str(fpath), framework="pt", device="cpu") as f:
        return f.get_tensor(hf_key).float().numpy()


def _quant_per_channel_i8(w_fp: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    wf = w_fp.astype(np.float64)
    mx = np.maximum(np.abs(wf).max(axis=1), 1e-8)
    wq = np.clip(np.rint(wf * 127.0 / mx[:, None]), -127, 127).astype(np.int8)
    return wq, mx / 127.0


def _quant_act_i8(a_fp: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    af = a_fp.astype(np.float64)
    mx = np.maximum(np.abs(af).max(axis=1), 1e-8)
    aq = np.clip(np.rint(af * 127.0 / mx[:, None]), -127, 127).astype(np.int8)
    return aq, mx / 127.0


def _cos_sqnr(ref: np.ndarray, est: np.ndarray) -> Tuple[float, float]:
    num = float(np.sum(ref * est))
    den = float(np.linalg.norm(ref) * np.linalg.norm(est))
    cos = num / max(1e-12, den)
    sig = float(np.mean(ref ** 2))
    err = float(np.mean((ref - est) ** 2))
    sqnr = 10.0 * np.log10(max(1e-12, sig) / max(1e-12, err))
    return cos, sqnr


def main() -> None:
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    models_dir = Path(os.environ.get(
        "GROQ_MODELS_DIR",
        Path(os.environ.get("GROQ_RUNS", Path.home() / "groq_runs")) / "models",
    ))

    comp = GroqModelCompiler(ii_planes=1, expected_flight=4, use_dual_mxm=True)
    summary: Dict[str, object] = {"models": {}, "overlays": {}}

    model_specs = [
        ("qwen2.5-3b", "qwen3b", [(0, 1024), (1024, 2048)]),
        ("qwen2.5-7b", "qwen7b", [(0, 1024), (1024, 2048), (2048, 3072), (3072, 3584)]),
    ]

    for mdir_name, short, k_ranges in model_specs:
        mdir = models_dir / mdir_name
        out_c = 64
        batch = 4
        packed = configured_inputs(mdir_name)
        if packed is None:
            wq_full = _load_sharded_tensor(mdir, "model.layers.0.self_attn.q_proj.weight")
            emb_full = _load_sharded_tensor(mdir, "model.embed_tokens.weight")
            full_shape = wq_full.shape
            w_full_slice = wq_full[:out_c, :]
            a_full_slice = emb_full[200 : 200 + batch, :]
        else:
            w_full_slice, a_full_slice, full_shape = packed
        width = k_ranges[-1][1]
        if (w_full_slice.shape != (out_c, width) or
                a_full_slice.shape != (batch, width) or full_shape[1] != width):
            raise ValueError(f"Incorrect full-K input shape for {mdir_name}")
        y_fp_full = a_full_slice.astype(np.float64) @ w_full_slice.astype(np.float64).T
        y_hw_accum = np.zeros_like(y_fp_full)
        tot_cyc = 0
        tot_ops = 0
        ov_tags: List[str] = []

        for oi, (k0, k1) in enumerate(k_ranges):
            tag = f"{short}_l0_wq_ov{oi}"
            ov_tags.append(tag)
            w_ov = w_full_slice[:, k0:k1]
            a_ov = a_full_slice[:, k0:k1]
            wq, sw = _quant_per_channel_i8(w_ov)
            aq, sa = _quant_act_i8(a_ov)

            y_fp_ov = a_ov.astype(np.float64) @ w_ov.astype(np.float64).T
            y_i32_ov = aq.astype(np.int32) @ wq.astype(np.int32).T
            y_hw_ov = y_i32_ov.astype(np.float64) * sa[:, None] * sw[None, :]
            y_hw_accum += y_hw_ov
            cos_ov, sqnr_ov = _cos_sqnr(y_fp_ov, y_hw_ov)

            compiled = comp.compile_linear_sequence(tag, [LinearOpSpec(tag, wq, aq, reuse_prev_act=False)])
            emit_cluster_binary(compiled, out / tag)
            st = dict(compiled.stats)
            ops_ov = int(2 * out_c * (k1 - k0) * batch)
            tot_cyc += int(st["total_cycles"])
            tot_ops += ops_ov
            st["model"] = mdir_name
            st["k_range"] = [k0, k1]
            st["weight_shape"] = [out_c, k1 - k0]
            st["full_layer_shape"] = [int(full_shape[0]), int(full_shape[1])]
            st["batch"] = batch
            st["w8a8_vs_fp32_cosine"] = round(cos_ov, 6)
            st["w8a8_vs_fp32_sqnr_db"] = round(sqnr_ov, 2)
            st["gops_at_332mhz"] = round(ops_ov * 0.332 / max(1, st["total_cycles"]), 2)
            summary["overlays"][tag] = st
            print(
                f"COMPILED {tag:18s}: K=[{k0:4d}:{k1:4d}] tiles={st['tiles']:2d} cyc={st['total_cycles']:4d} "
                f"imem={st['max_compressed_imem_depth']:3d}/1024 cos={cos_ov:.6f} sqnr={sqnr_ov:.2f}dB gops@332M={st['gops_at_332mhz']}",
                flush=True,
            )

        cos_full, sqnr_full = _cos_sqnr(y_fp_full, y_hw_accum)
        summary["models"][mdir_name] = dict(
            full_k_dim=int(full_shape[1]),
            full_layer_shape=[int(full_shape[0]), int(full_shape[1])],
            verified_out_channels=out_c,
            batch=batch,
            num_overlays=len(k_ranges),
            overlay_tags=ov_tags,
            total_cycles_all_overlays=tot_cyc,
            total_int8_ops=tot_ops,
            effective_gops_at_332mhz=round(tot_ops * 0.332 / max(1, tot_cyc), 2),
            accumulated_full_k_cosine=round(cos_full, 6),
            accumulated_full_k_sqnr_db=round(sqnr_full, 2),
        )
        print(
            f"=== FULL-K ACCUM {mdir_name} ({out_c}x{full_shape[1]}, {len(k_ranges)} overlays): "
            f"cyc={tot_cyc} gops@332M={summary['models'][mdir_name]['effective_gops_at_332mhz']} "
            f"FULL-K Cos={cos_full:.6f} SQNR={sqnr_full:.2f}dB ===",
            flush=True,
        )

    (out / "prepare_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
