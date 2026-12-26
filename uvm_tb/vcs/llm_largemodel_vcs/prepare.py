#!/usr/bin/env python3
"""Prepare 4 real large-model Layer-0 Weight-Paged Overlays (Stories15M, Stories110M, Qwen2.5-0.5B, Qwen2.5-1.5B)
for bit-exact 8-chip VCS RTL verification on `groq_programmable_cluster`."""
from __future__ import annotations

import json
import os
from pathlib import Path
import struct
import sys
from typing import Tuple
import numpy as np

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))

from compiler.groq_model_compiler import GroqModelCompiler, LinearOpSpec, emit_cluster_binary
from uvm_tb.vcs.layer0_inputs import configured_inputs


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


def _load_llama2c_l0_wq(bin_path: Path) -> Tuple[np.ndarray, np.ndarray]:
    raw = bin_path.read_bytes()
    dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_raw, seq_len = struct.unpack("<7i", raw[:28])
    vocab_size = abs(vocab_raw)
    arr = np.frombuffer(raw, dtype=np.float32, offset=28)
    off = 0
    emb = arr[off : off + vocab_size * dim].reshape(vocab_size, dim).copy()
    off += vocab_size * dim
    off += n_layers * dim  # skip rms_att
    wq0 = arr[off : off + dim * dim].reshape(dim, dim).copy()
    return wq0, emb[:4]


def _load_qwen_l0_wq(model_dir: Path) -> Tuple[np.ndarray, np.ndarray]:
    from safetensors.torch import load_file  # type: ignore

    sd = load_file(str(model_dir / "model.safetensors"), device="cpu")
    wq0 = sd["model.layers.0.self_attn.q_proj.weight"].float().numpy()
    emb = sd["model.embed_tokens.weight"][100:104].float().numpy()
    return wq0, emb


def main() -> None:
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    models_dir = Path(os.environ.get(
        "GROQ_MODELS_DIR",
        Path(os.environ.get("GROQ_RUNS", Path.home() / "groq_runs")) / "models",
    ))

    specs = [
        ("stories15m_l0_wq_d288", "llama2c", models_dir / "stories15M.bin", 128, 288),
        ("stories110m_l0_wq_d768", "llama2c", models_dir / "stories110M.bin", 64, 768),
        ("qwen05b_l0_wq_d896", "qwen2", models_dir / "qwen2.5-0.5b", 64, 896),
        ("qwen15b_l0_wq_d1024slice", "qwen2", models_dir / "qwen2.5-1.5b", 64, 1024),
    ]

    summary = {"overlays": {}}
    comp = GroqModelCompiler(ii_planes=1, expected_flight=4, use_dual_mxm=True)

    for tag, kind, path, out_c, in_k in specs:
        packed = configured_inputs(path.name)
        if packed is None:
            loader = _load_llama2c_l0_wq if kind == "llama2c" else _load_qwen_l0_wq
            wq_full, act_full = loader(path)
            full_shape = wq_full.shape
            w_slice = wq_full[:out_c, :in_k]
            a_slice = act_full[:4, :in_k]
        else:
            w_slice, a_slice, full_shape = packed
        if w_slice.shape != (out_c, in_k) or a_slice.shape != (4, in_k):
            raise ValueError(f"Incorrect projection input shape for {tag}")
        wq, sw = _quant_per_channel_i8(w_slice)
        aq, sa = _quant_act_i8(a_slice)

        # Verify W8A8 vs FP32 cosine & SQNR on this real large-model layer slice
        y_fp = a_slice.astype(np.float64) @ w_slice.astype(np.float64).T
        y_i32 = aq.astype(np.int32) @ wq.astype(np.int32).T
        y_hw = y_i32.astype(np.float64) * sa[:, None] * sw[None, :]
        num = float(np.sum(y_fp * y_hw))
        den = float(np.linalg.norm(y_fp) * np.linalg.norm(y_hw))
        cos_sim = num / max(1e-12, den)
        err_p = float(np.mean((y_fp - y_hw) ** 2))
        sig_p = float(np.mean(y_fp ** 2))
        sqnr_db = 10.0 * np.log10(max(1e-12, sig_p) / max(1e-12, err_p))

        compiled = comp.compile_linear_sequence(tag, [LinearOpSpec(tag, wq, aq, reuse_prev_act=False)])
        emit_cluster_binary(compiled, out / tag)
        st = dict(compiled.stats)
        st["weight_shape"] = [int(w_slice.shape[0]), int(w_slice.shape[1])]
        st["full_layer_shape"] = [int(full_shape[0]), int(full_shape[1])]
        st["batch"] = int(a_slice.shape[0])
        st["k_chunks_64"] = int((in_k + 63) // 64)
        st["w8a8_vs_fp32_cosine"] = round(cos_sim, 6)
        st["w8a8_vs_fp32_sqnr_db"] = round(sqnr_db, 2)
        st["total_int8_ops"] = int(2 * out_c * in_k * 4)
        st["gops_at_332mhz"] = round(st["total_int8_ops"] * 0.332 / max(1, st["total_cycles"]), 2)
        summary["overlays"][tag] = st
        print(
            f"COMPILED {tag:25s}: shape={out_c}x{in_k} (B=4) tiles={st['tiles']:2d} cyc={st['total_cycles']:4d} "
            f"imem={st['max_compressed_imem_depth']:3d}/1024 comp={st['nop_delay_compression_ratio']:5.1f}x "
            f"cos={cos_sim:.6f} sqnr={sqnr_db:.2f}dB gops@332M={st['gops_at_332mhz']}",
            flush=True,
        )

    (out / "prepare_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
