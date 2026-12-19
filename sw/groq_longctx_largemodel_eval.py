#!/usr/bin/env python3
"""
Groq LPU / LPX Multi-Scale Real-Model & Long-Context Hardware-Accurate Evaluator.

Evaluates real open-source LLM checkpoints spanning ~6,000x parameter scale
(Stories260K -> Stories15M -> Stories110M -> Qwen2.5-0.5B -> Qwen2.5-1.5B)
across context lengths L = 128 .. 8,192 tokens on GPU using bit-/math-accurate
models of our verified Groq RTL engines:
  1. `fp_ref`:             FP32/FP16 reference baseline
  2. `groq_w8a8`:          Per-channel INT8 weight + dynamic INT8 activation (groq_mxm_slice)
  3. `groq_w8a8_mxfp8kv`:  W8A8 + bit-exact RTL 2x MXFP8_E4M3 KV-Cache (groq_c2c_kv_quant_rx_engine)
  4. `groq_w8a8_nvfp4kv`:  W8A8 + bit-exact RTL 4x NVFP4_E2M1 KV-Cache (full 4-exp e_max-3)
  5. `groq_nvfp4w_mxfp8kv`:RTL 16-elem NVFP4_E4M3-Scale weights (groq_mxfp8_nvfp4_dot_engine) + 2x MXFP8-KV

Runs two real benchmarks:
  A. Real-corpus Long-Context Perplexity (TinyStories-valid & WikiText-2) + Top-1/Top-5/Cosine agreement.
  B. Needle-in-a-Haystack (Passkey Retrieval) across L = 512..8,192 x 3 depths (15%, 50%, 85%).
"""
from __future__ import annotations

import argparse
import gc
import json
import math
import os
from pathlib import Path
import struct
import sys
import time
from typing import Dict, List, Optional, Tuple
import numpy as np
import torch
import torch.nn.functional as F

# =============================================================================
# 1. Bit-Exact GPU Emulators of Verified Groq LPU / LPX RTL Quantization Engines
# =============================================================================
_E2M1_LEVELS: Optional[torch.Tensor] = None


def _get_e2m1_levels(device: torch.device) -> torch.Tensor:
    global _E2M1_LEVELS
    if _E2M1_LEVELS is None or _E2M1_LEVELS.device != device:
        _E2M1_LEVELS = torch.tensor([0.0, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0], dtype=torch.float32, device=device)
    return _E2M1_LEVELS


def rtl_quant_fp8_e4m3_pos(x: torch.Tensor) -> torch.Tensor:
    """Quantize positive FP32 scale factors to IEEE/OCP FP8 E4M3 (bias=7, 3-bit mantissa, max=448)."""
    x = x.clamp(min=0.0, max=448.0)
    zero = x < (2.0 ** -9)
    bits = x.clamp(min=2.0 ** -9).view(torch.int32)
    exp = ((bits >> 23) & 0xFF) - 127
    # Round 3-bit mantissa (bits [22:20], round bit [19]) with strict 4-bit mask!
    mant3 = (((bits >> 19) & 0xF) + 1) >> 1
    carry = mant3 >> 3
    mant3 = mant3 & 0x7
    exp = exp + carry
    # Normal range for E4M3: exp in [-6, 8] (exp==8 allows mant<=6 -> 448)
    sub = exp < -6
    val_norm = (1.0 + mant3.float() * 0.125) * torch.ldexp(torch.ones_like(x), exp.clamp(-6, 8))
    val_sub = torch.round(x * 512.0) / 512.0
    out = torch.where(sub, val_sub, val_norm).clamp(max=448.0)
    return torch.where(zero, torch.zeros_like(out), out)


def rtl_kv_quant_mxfp8_e4m3(x: torch.Tensor, block_size: int = 16) -> torch.Tensor:
    """Bit-exact emulator of repaired `rtl/groq_c2c_kv_quant_rx_engine.sv` QUANT_BF16_TO_MXFP8_E4M3
    (full 14-exp scale=e_max-14 => 16,384x dynamic range + 1-bit round-to-nearest on frac7[3])."""
    orig_dtype = x.dtype
    orig_shape = x.shape
    xf = x.float().reshape(-1, block_size)
    bits = xf.contiguous().view(torch.int32)
    sign = (bits >> 31) & 1
    exp8 = (bits >> 23) & 0xFF
    frac7 = (bits >> 16) & 0x7F  # Exact BF16 7-bit mantissa

    finite_nz = (exp8 > 0) & (exp8 < 255)
    f_exp = torch.where(finite_nz, exp8, torch.zeros_like(exp8))
    e_max, _ = f_exp.max(dim=-1, keepdim=True)
    has_nz = finite_nz.any(dim=-1, keepdim=True)
    e_max = torch.where(has_nz, e_max, torch.full_like(e_max, 127))
    scale_e8m0 = (e_max - 14).clamp(min=0)

    rel_exp = exp8 - scale_e8m0
    under = (~finite_nz) | (exp8 <= scale_e8m0)
    m8_rnd = ((frac7 >> 4) & 0x7) + ((frac7 >> 3) & 1)
    e8_rnd = rel_exp + (m8_rnd >> 3)
    over = (exp8 == 255) | (e8_rnd > 14)
    q_exp = torch.where(over, torch.full_like(e8_rnd, 14), e8_rnd.clamp(min=0, max=14))
    q_mant = torch.where(over, torch.full_like(m8_rnd, 7), m8_rnd & 0x7)

    mag = (1.0 + q_mant.float() * 0.125) * torch.ldexp(torch.ones_like(xf), (scale_e8m0 + q_exp - 127).clamp(-126, 127))
    mag = torch.where(under, torch.zeros_like(mag), mag)
    out = torch.where(sign.bool(), -mag, mag)
    return out.reshape(orig_shape).to(orig_dtype)


def rtl_kv_quant_nvfp4_e2m1(x: torch.Tensor, block_size: int = 16) -> torch.Tensor:
    """Bit-exact emulator of repaired `rtl/groq_c2c_kv_quant_rx_engine.sv` QUANT_BF16_TO_NVFP4_E2M1
    (4x compression, scale=e_max-3, 1-bit round-to-nearest + [0.5, 1.0) subnormal rounding)."""
    orig_dtype = x.dtype
    orig_shape = x.shape
    xf = x.float().reshape(-1, block_size)
    bits = xf.contiguous().view(torch.int32)
    sign = (bits >> 31) & 1
    exp8 = (bits >> 23) & 0xFF
    frac7 = (bits >> 16) & 0x7F

    finite_nz = (exp8 > 0) & (exp8 < 255)
    f_exp = torch.where(finite_nz, exp8, torch.zeros_like(exp8))
    e_max, _ = f_exp.max(dim=-1, keepdim=True)
    has_nz = finite_nz.any(dim=-1, keepdim=True)
    e_max = torch.where(has_nz, e_max, torch.full_like(e_max, 127))
    scale_e8m0 = (e_max - 3).clamp(min=0)

    rel_exp = exp8 - scale_e8m0
    m1_top = (frac7 >> 6) & 1
    m4_rnd = m1_top + ((frac7 >> 5) & 1)
    e4_rnd = rel_exp + (m4_rnd >> 1)
    m4_bit = m4_rnd & 1

    is_sub = finite_nz & ((exp8 + 1) == scale_e8m0)
    is_eq = finite_nz & (exp8 == scale_e8m0)
    is_norm = finite_nz & (exp8 > scale_e8m0) & (e4_rnd <= 3)
    is_over = (exp8 == 255) | (finite_nz & (exp8 > scale_e8m0) & (e4_rnd >= 4))

    base_2 = torch.ldexp(torch.ones_like(xf), (scale_e8m0 - 127).clamp(-126, 126))
    mag_sub = 1.0 * base_2
    mag_eq = torch.where(m1_top.bool(), 2.0 * base_2, 1.0 * base_2)
    mag_norm = (1.0 + 0.5 * m4_bit.float()) * torch.ldexp(torch.ones_like(xf), (scale_e8m0 + e4_rnd.clamp(1, 3) - 127).clamp(-126, 127))
    mag_over = 1.5 * torch.ldexp(torch.ones_like(xf), (scale_e8m0 + 3 - 127).clamp(-126, 127))

    mag = torch.zeros_like(xf)
    mag = torch.where(is_sub, mag_sub, mag)
    mag = torch.where(is_eq, mag_eq, mag)
    mag = torch.where(is_norm, mag_norm, mag)
    mag = torch.where(is_over, mag_over, mag)
    out = torch.where(sign.bool(), -mag, mag)
    return out.reshape(orig_shape).to(orig_dtype)


def rtl_kv_quant_mxint8(x: torch.Tensor, block_size: int = 16) -> torch.Tensor:
    """Bit-exact emulator of `rtl/groq_c2c_kv_quant_rx_engine.sv` MXINT8 (mxint8_en_i=1, 2x compression,
    7-bit linear mantissa + sign + E8M0 shared barrel-shift scale = e_max + 1)."""
    orig_dtype = x.dtype
    orig_shape = x.shape
    xf = x.float().reshape(-1, block_size)
    bits = xf.contiguous().view(torch.int32)
    sign = (bits >> 31) & 1
    exp8 = (bits >> 23) & 0xFF
    frac7 = (bits >> 16) & 0x7F

    finite_nz = (exp8 > 0) & (exp8 < 255)
    f_exp = torch.where(finite_nz, exp8, torch.zeros_like(exp8))
    e_max, _ = f_exp.max(dim=-1, keepdim=True)
    has_nz = finite_nz.any(dim=-1, keepdim=True)
    e_max = torch.where(has_nz, e_max, torch.full_like(e_max, 127))
    scale_e8m0 = (e_max + 1).clamp(max=254)

    sh_diff = (e_max - exp8).clamp(min=0, max=8)
    mant9 = 128 + frac7  # {1'b1, frac7}
    # Pure barrel right-shift with 1-bit round-to-nearest matching RTL case(sh_diff)
    sh = sh_diff + 1
    rnd_add = torch.ldexp(torch.ones_like(xf), (sh_diff).clamp(0, 7)).to(torch.int32)
    mag8 = torch.where(sh_diff >= 8, torch.zeros_like(mant9), (mant9 + rnd_add) >> sh.clamp(1, 8))
    mag7 = torch.where(exp8 == 255, torch.full_like(mag8, 127), mag8.clamp(max=127))
    mag7 = torch.where(exp8 == 0, torch.zeros_like(mag7), mag7)
    signed_i8 = torch.where(sign.bool(), -mag7, mag7).float()
    step = torch.ldexp(torch.ones_like(xf), (scale_e8m0 - 127 - 7).clamp(-126, 126))
    return (signed_i8 * step).reshape(orig_shape).to(orig_dtype)


def quantize_weight_w8_per_channel(w: torch.Tensor) -> torch.Tensor:
    """Symmetric per-channel INT8 weight quantization matching `groq_mxm_slice`."""
    wf = w.float()
    mx = wf.abs().amax(dim=-1, keepdim=True).clamp(min=1e-8)
    s = mx / 127.0
    wq = torch.round(wf / s).clamp(-127.0, 127.0) * s
    return wq.to(w.dtype)


def quantize_weight_nvfp4_e4m3(w: torch.Tensor, block_size: int = 16) -> torch.Tensor:
    """16-element microscaling NVFP4 (E2M1 + FP8 E4M3 block scale) matching repaired `groq_mxfp8_nvfp4_dot_engine`."""
    orig_shape = w.shape
    orig_dtype = w.dtype
    wf = w.float()
    pad = (-wf.shape[-1]) % block_size
    if pad:
        wf = F.pad(wf, (0, pad))
    blk = wf.reshape(-1, block_size)
    amax = blk.abs().amax(dim=-1, keepdim=True)
    # Normalize per-row tensor scale so block scales fall cleanly in FP8 E4M3 normal range
    row_scale = amax.max().clamp(min=1e-8) / 32.0
    s_blk = rtl_quant_fp8_e4m3_pos((amax / (6.0 * row_scale)).clamp(min=0.0)) * row_scale
    safe_s = torch.where(s_blk > 0, s_blk, torch.ones_like(s_blk))
    normed = blk / safe_s
    levels = _get_e2m1_levels(w.device)
    sgn = torch.sign(normed)
    an = normed.abs().unsqueeze(-1)
    idx = (an - levels).abs().argmin(dim=-1)
    q = sgn * levels[idx] * s_blk
    q = q.reshape(wf.shape)
    if pad:
        q = q[..., : orig_shape[-1]]
    return q.reshape(orig_shape).to(orig_dtype)


def quantize_act_int8_dynamic(x: torch.Tensor) -> torch.Tensor:
    """Per-token dynamic symmetric INT8 activation quantization matching `groq_story_decode` / MXM."""
    xf = x.float()
    mx = xf.abs().amax(dim=-1, keepdim=True).clamp(min=1e-8)
    s = mx / 127.0
    return (torch.round(xf / s).clamp(-127.0, 127.0) * s).to(x.dtype)


# =============================================================================
# 2. Unified GPU Transformer Runner (llama2.c + HuggingFace Qwen2 Safetensors)
# =============================================================================
class GroqGpuTransformer:
    """Memory-lean GPU Transformer supporting exact Groq RTL weight & KV quantization modes."""

    def __init__(self, cfg: Dict[str, object], weights: Dict[str, torch.Tensor], dtype: torch.dtype, device: torch.device) -> None:
        self.cfg = cfg
        self.dtype = dtype
        self.device = device
        self.dim = int(cfg["dim"])
        self.hidden_dim = int(cfg["hidden_dim"])
        self.n_layers = int(cfg["n_layers"])
        self.n_heads = int(cfg["n_heads"])
        self.n_kv_heads = int(cfg["n_kv_heads"])
        self.head_dim = self.dim // self.n_heads
        self.vocab_size = int(cfg["vocab_size"])
        self.rms_eps = float(cfg.get("rms_eps", 1e-5))
        self.rope_theta = float(cfg.get("rope_theta", 10000.0))
        self.rope_interleaved = bool(cfg.get("rope_interleaved", False))
        self.raw_weights = weights
        self.active_mode = ""
        self._cached_w_kind = ""
        self.active_weights: Dict[str, torch.Tensor] = {}
        self.set_mode("fp_ref")

    def set_mode(self, mode: str) -> None:
        """Prepare quantized linear weights on GPU (cached by w_kind for 5x speedup!)."""
        self.active_mode = mode
        w_kind = "fp"
        if mode in ("groq_w8a8", "groq_w8a8_mxfp8kv", "groq_w8a8_mxint8kv", "groq_w8a8_k8v4", "groq_w8a8_kint8v4", "groq_w8a8_nvfp4kv"):
            w_kind = "w8"
        elif mode in ("groq_nvfp4w_mxfp8kv", "groq_nvfp4w_mxint8kv"):
            w_kind = "nvfp4"
        self.act_quant = (w_kind != "fp")
        self.kv_mode = "none"
        if "mxint8kv" in mode:
            self.kv_mode = "mxint8"
        elif "mxfp8kv" in mode:
            self.kv_mode = "mxfp8"
        elif "kint8v4" in mode:
            self.kv_mode = "kint8v4"
        elif "k8v4" in mode:
            self.kv_mode = "k8v4"
        elif "nvfp4kv" in mode:
            self.kv_mode = "nvfp4"

        if w_kind == self._cached_w_kind and self.active_weights:
            return
        self._cached_w_kind = w_kind
        self.active_weights.clear()
        torch.cuda.empty_cache()
        for k, t in self.raw_weights.items():
            tg = t.to(device=self.device, dtype=self.dtype)
            is_proj = any(k.endswith(suf) for suf in (".wq", ".wk", ".wv", ".wo", ".w1", ".w2", ".w3", "lm_head"))
            if is_proj and w_kind == "w8":
                tg = quantize_weight_w8_per_channel(tg)
            elif is_proj and w_kind == "nvfp4":
                tg = quantize_weight_w8_per_channel(tg) if k == "lm_head" else quantize_weight_nvfp4_e4m3(tg)
            self.active_weights[k] = tg

    def _quant_kv(self, k: torch.Tensor, v: torch.Tensor, T: int) -> Tuple[torch.Tensor, torch.Tensor]:
        if self.kv_mode == "none":
            return k, v
        kf = k.transpose(1, 2).contiguous().view(1, T, -1)
        vf = v.transpose(1, 2).contiguous().view(1, T, -1)
        if self.kv_mode == "mxint8":
            kf = rtl_kv_quant_mxint8(kf)
            vf = rtl_kv_quant_mxint8(vf)
        elif self.kv_mode == "mxfp8":
            kf = rtl_kv_quant_mxfp8_e4m3(kf)
            vf = rtl_kv_quant_mxfp8_e4m3(vf)
        elif self.kv_mode == "kint8v4":
            kf = rtl_kv_quant_mxint8(kf)
            vf = rtl_kv_quant_nvfp4_e2m1(vf)
        elif self.kv_mode == "k8v4":
            kf = rtl_kv_quant_mxfp8_e4m3(kf)
            vf = rtl_kv_quant_nvfp4_e2m1(vf)
        elif self.kv_mode == "nvfp4":
            kf = rtl_kv_quant_nvfp4_e2m1(kf)
            vf = rtl_kv_quant_nvfp4_e2m1(vf)
        return (
            kf.view(1, T, self.n_kv_heads, self.head_dim).transpose(1, 2),
            vf.view(1, T, self.n_kv_heads, self.head_dim).transpose(1, 2),
        )

    def _rmsnorm(self, x: torch.Tensor, g: torch.Tensor) -> torch.Tensor:
        xf = x.float()
        inv = torch.rsqrt(xf.pow(2).mean(dim=-1, keepdim=True) + self.rms_eps)
        return (xf * inv).to(x.dtype) * g

    def _linear(self, x: torch.Tensor, w: torch.Tensor, b: Optional[torch.Tensor] = None) -> torch.Tensor:
        if self.act_quant:
            x = quantize_act_int8_dynamic(x)
        return F.linear(x, w, b)

    def _rope(self, q: torch.Tensor, k: torch.Tensor, pos: torch.Tensor) -> Tuple[torch.Tensor, torch.Tensor]:
        # q: (1, H, T, hd), k: (1, Hkv, T, hd), pos: (T,)
        hd = self.head_dim
        half = hd // 2
        inv_freq = 1.0 / (self.rope_theta ** (torch.arange(0, hd, 2, device=self.device, dtype=torch.float32) / float(hd)))
        ang = torch.outer(pos.float(), inv_freq)  # (T, half)
        co = torch.cos(ang)[None, None, :, :]
        si = torch.sin(ang)[None, None, :, :]

        def rot(z: torch.Tensor) -> torch.Tensor:
            zf = z.float()
            if self.rope_interleaved:
                # llama2.c interleaved pairs (0,1), (2,3)...
                u = zf[..., 0::2]
                v = zf[..., 1::2]
                o0 = u * co - v * si
                o1 = u * si + v * co
                return torch.stack((o0, o1), dim=-1).flatten(-2).to(z.dtype)
            # HuggingFace Qwen2 / Llama half-split (0..half-1, half..hd-1)
            u = zf[..., :half]
            v = zf[..., half:]
            o0 = u * co - v * si
            o1 = u * si + v * co
            return torch.cat((o0, o1), dim=-1).to(z.dtype)

        return rot(q), rot(k)

    @torch.no_grad()
    def forward_hidden(self, token_ids: torch.Tensor, chunk_size: int = 512) -> torch.Tensor:
        """Full causal forward returning final RMSNorm hidden states (T, dim) on GPU (~24 MB even at L=8,192!)."""
        T = int(token_ids.numel())
        ids = token_ids.to(self.device)
        x = F.embedding(ids, self.active_weights["emb"]).unsqueeze(0)  # (1, T, dim)
        gqa_rep = self.n_heads // self.n_kv_heads
        pos_all = torch.arange(T, device=self.device)
        scale = 1.0 / math.sqrt(self.head_dim)

        for l in range(self.n_layers):
            p = f"l{l}"
            h = self._rmsnorm(x, self.active_weights[f"{p}.rms_att"])
            q = self._linear(h, self.active_weights[f"{p}.wq"], self.active_weights.get(f"{p}.bq"))
            k = self._linear(h, self.active_weights[f"{p}.wk"], self.active_weights.get(f"{p}.bk"))
            v = self._linear(h, self.active_weights[f"{p}.wv"], self.active_weights.get(f"{p}.bv"))

            q = q.view(1, T, self.n_heads, self.head_dim).transpose(1, 2)
            k = k.view(1, T, self.n_kv_heads, self.head_dim).transpose(1, 2)
            v = v.view(1, T, self.n_kv_heads, self.head_dim).transpose(1, 2)
            q, k = self._rope(q, k, pos_all)
            k, v = self._quant_kv(k, v, T)

            if gqa_rep > 1:
                k_exp = k.repeat_interleave(gqa_rep, dim=1)
                v_exp = v.repeat_interleave(gqa_rep, dim=1)
            else:
                k_exp, v_exp = k, v

            attn_chunks = []
            for s0 in range(0, T, chunk_size):
                s1 = min(T, s0 + chunk_size)
                qc = q[:, :, s0:s1, :]
                kc = k_exp[:, :, :s1, :]
                vc = v_exp[:, :, :s1, :]
                scores = torch.matmul(qc.float(), kc.float().transpose(-2, -1)) * scale
                q_idx = torch.arange(s0, s1, device=self.device)[:, None]
                k_idx = torch.arange(0, s1, device=self.device)[None, :]
                scores = scores.masked_fill(k_idx > q_idx, float("-inf"))
                probs = F.softmax(scores, dim=-1)
                oc = torch.matmul(probs, vc.float()).to(self.dtype)
                attn_chunks.append(oc)
            attn_out = torch.cat(attn_chunks, dim=2).transpose(1, 2).contiguous().view(1, T, self.dim)
            x = x + self._linear(attn_out, self.active_weights[f"{p}.wo"])

            h2 = self._rmsnorm(x, self.active_weights[f"{p}.rms_ffn"])
            gate = self._linear(h2, self.active_weights[f"{p}.w1"])
            up = self._linear(h2, self.active_weights[f"{p}.w3"])
            act = F.silu(gate.float()).to(self.dtype) * up
            x = x + self._linear(act, self.active_weights[f"{p}.w2"])

        return self._rmsnorm(x, self.active_weights["rms_final"]).squeeze(0)  # (T, dim) on GPU


    @torch.no_grad()
    def greedy_generate(self, prompt_ids: List[int], max_new_tokens: int = 16, chunk_size: int = 512) -> List[int]:
        """Exact autoregressive generation with persistent quantized KV-cache (used for Passkey / Needle-in-a-Haystack)."""
        ids = torch.tensor(prompt_ids, dtype=torch.long, device=self.device)
        T = int(ids.numel())
        x = F.embedding(ids, self.active_weights["emb"]).unsqueeze(0)
        gqa_rep = self.n_heads // self.n_kv_heads
        pos_all = torch.arange(T, device=self.device)
        scale = 1.0 / math.sqrt(self.head_dim)

        kv_cache: List[Tuple[torch.Tensor, torch.Tensor]] = []
        for l in range(self.n_layers):
            p = f"l{l}"
            h = self._rmsnorm(x, self.active_weights[f"{p}.rms_att"])
            q = self._linear(h, self.active_weights[f"{p}.wq"], self.active_weights.get(f"{p}.bq"))
            k = self._linear(h, self.active_weights[f"{p}.wk"], self.active_weights.get(f"{p}.bk"))
            v = self._linear(h, self.active_weights[f"{p}.wv"], self.active_weights.get(f"{p}.bv"))
            q = q.view(1, T, self.n_heads, self.head_dim).transpose(1, 2)
            k = k.view(1, T, self.n_kv_heads, self.head_dim).transpose(1, 2)
            v = v.view(1, T, self.n_kv_heads, self.head_dim).transpose(1, 2)
            q, k = self._rope(q, k, pos_all)
            k, v = self._quant_kv(k, v, T)
            kv_cache.append((k, v))
            k_exp = k.repeat_interleave(gqa_rep, dim=1) if gqa_rep > 1 else k
            v_exp = v.repeat_interleave(gqa_rep, dim=1) if gqa_rep > 1 else v
            attn_chunks = []
            for s0 in range(0, T, chunk_size):
                s1 = min(T, s0 + chunk_size)
                sc = torch.matmul(q[:, :, s0:s1, :].float(), k_exp[:, :, :s1, :].float().transpose(-2, -1)) * scale
                q_idx = torch.arange(s0, s1, device=self.device)[:, None]
                k_idx = torch.arange(0, s1, device=self.device)[None, :]
                sc = sc.masked_fill(k_idx > q_idx, float("-inf"))
                attn_chunks.append(torch.matmul(F.softmax(sc, dim=-1), v_exp[:, :, :s1, :].float()).to(self.dtype))
            attn_out = torch.cat(attn_chunks, dim=2).transpose(1, 2).contiguous().view(1, T, self.dim)
            x = x + self._linear(attn_out, self.active_weights[f"{p}.wo"])
            h2 = self._rmsnorm(x, self.active_weights[f"{p}.rms_ffn"])
            act = F.silu(self._linear(h2, self.active_weights[f"{p}.w1"]).float()).to(self.dtype) * self._linear(h2, self.active_weights[f"{p}.w3"])
            x = x + self._linear(act, self.active_weights[f"{p}.w2"])

        last_h = self._rmsnorm(x[:, -1:, :], self.active_weights["rms_final"])
        logits = self._linear(last_h, self.active_weights["lm_head"]).float()
        generated: List[int] = []
        nxt = int(logits.argmax(dim=-1).item())
        generated.append(nxt)
        cur_pos = T

        for _ in range(max_new_tokens - 1):
            tid = torch.tensor([nxt], dtype=torch.long, device=self.device)
            x = F.embedding(tid, self.active_weights["emb"]).unsqueeze(0)
            pos_t = torch.tensor([cur_pos], device=self.device)
            for l in range(self.n_layers):
                p = f"l{l}"
                h = self._rmsnorm(x, self.active_weights[f"{p}.rms_att"])
                q = self._linear(h, self.active_weights[f"{p}.wq"], self.active_weights.get(f"{p}.bq"))
                k = self._linear(h, self.active_weights[f"{p}.wk"], self.active_weights.get(f"{p}.bk"))
                v = self._linear(h, self.active_weights[f"{p}.wv"], self.active_weights.get(f"{p}.bv"))
                q = q.view(1, 1, self.n_heads, self.head_dim).transpose(1, 2)
                k = k.view(1, 1, self.n_kv_heads, self.head_dim).transpose(1, 2)
                v = v.view(1, 1, self.n_kv_heads, self.head_dim).transpose(1, 2)
                q, k = self._rope(q, k, pos_t)
                k, v = self._quant_kv(k, v, 1)
                kp, vp = kv_cache[l]
                k_all = torch.cat((kp, k), dim=2)
                v_all = torch.cat((vp, v), dim=2)
                kv_cache[l] = (k_all, v_all)
                k_exp = k_all.repeat_interleave(gqa_rep, dim=1) if gqa_rep > 1 else k_all
                v_exp = v_all.repeat_interleave(gqa_rep, dim=1) if gqa_rep > 1 else v_all
                sc = torch.matmul(q.float(), k_exp.float().transpose(-2, -1)) * scale
                oc = torch.matmul(F.softmax(sc, dim=-1), v_exp.float()).to(self.dtype)
                attn_out = oc.transpose(1, 2).contiguous().view(1, 1, self.dim)
                x = x + self._linear(attn_out, self.active_weights[f"{p}.wo"])
                h2 = self._rmsnorm(x, self.active_weights[f"{p}.rms_ffn"])
                act = F.silu(self._linear(h2, self.active_weights[f"{p}.w1"]).float()).to(self.dtype) * self._linear(h2, self.active_weights[f"{p}.w3"])
                x = x + self._linear(act, self.active_weights[f"{p}.w2"])
            last_h = self._rmsnorm(x, self.active_weights["rms_final"])
            logits = self._linear(last_h, self.active_weights["lm_head"]).float()
            nxt = int(logits.argmax(dim=-1).item())
            generated.append(nxt)
            cur_pos += 1
        return generated


# =============================================================================
# 3. Universal Checkpoint Loaders (llama2.c & HuggingFace Qwen2 Safetensors)
# =============================================================================
def load_llama2c_for_gpu(bin_path: Path) -> Tuple[Dict[str, object], Dict[str, torch.Tensor]]:
    raw = bin_path.read_bytes()
    dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_raw, seq_len = struct.unpack("<7i", raw[:28])
    shared = vocab_raw > 0
    vocab_size = abs(vocab_raw)
    head_dim = dim // n_heads
    kv_dim = head_dim * n_kv_heads
    arr = np.frombuffer(raw, dtype=np.float32, offset=28)
    off = 0

    def take(shape: Tuple[int, ...]) -> torch.Tensor:
        nonlocal off
        n = int(np.prod(shape))
        t = torch.from_numpy(arr[off : off + n].reshape(shape).copy())
        off += n
        return t

    w: Dict[str, torch.Tensor] = {}
    w["emb"] = take((vocab_size, dim))
    rms_att = take((n_layers, dim))
    wq = take((n_layers, dim, dim))
    wk = take((n_layers, kv_dim, dim))
    wv = take((n_layers, kv_dim, dim))
    wo = take((n_layers, dim, dim))
    rms_ffn = take((n_layers, dim))
    w1 = take((n_layers, hidden_dim, dim))
    w2 = take((n_layers, dim, hidden_dim))
    w3 = take((n_layers, hidden_dim, dim))
    w["rms_final"] = take((dim,))
    if not shared and off + vocab_size * dim <= len(arr):
        w["lm_head"] = take((vocab_size, dim))
    else:
        w["lm_head"] = w["emb"]

    for l in range(n_layers):
        p = f"l{l}"
        w[f"{p}.rms_att"] = rms_att[l]
        w[f"{p}.wq"] = wq[l]
        w[f"{p}.wk"] = wk[l]
        w[f"{p}.wv"] = wv[l]
        w[f"{p}.wo"] = wo[l]
        w[f"{p}.rms_ffn"] = rms_ffn[l]
        w[f"{p}.w1"] = w1[l]
        w[f"{p}.w2"] = w2[l]
        w[f"{p}.w3"] = w3[l]

    cfg = dict(
        name=bin_path.stem,
        family="llama2c",
        dim=dim,
        hidden_dim=hidden_dim,
        n_layers=n_layers,
        n_heads=n_heads,
        n_kv_heads=n_kv_heads,
        vocab_size=vocab_size,
        seq_len=seq_len,
        rms_eps=1e-5,
        rope_theta=10000.0,
        rope_interleaved=True,
    )
    return cfg, w


def load_qwen2_safetensors(model_dir: Path) -> Tuple[Dict[str, object], Dict[str, torch.Tensor]]:
    from safetensors.torch import load_file  # type: ignore

    meta = json.loads((model_dir / "config.json").read_text(encoding="utf-8"))
    sd = load_file(str(model_dir / "model.safetensors"), device="cpu")
    n_layers = int(meta["num_hidden_layers"])
    w: Dict[str, torch.Tensor] = {
        "emb": sd["model.embed_tokens.weight"],
        "rms_final": sd["model.norm.weight"],
        "lm_head": sd.get("lm_head.weight", sd["model.embed_tokens.weight"]),
    }
    for l in range(n_layers):
        p = f"l{l}"
        hp = f"model.layers.{l}"
        w[f"{p}.rms_att"] = sd[f"{hp}.input_layernorm.weight"]
        w[f"{p}.wq"] = sd[f"{hp}.self_attn.q_proj.weight"]
        w[f"{p}.wk"] = sd[f"{hp}.self_attn.k_proj.weight"]
        w[f"{p}.wv"] = sd[f"{hp}.self_attn.v_proj.weight"]
        if f"{hp}.self_attn.q_proj.bias" in sd:
            w[f"{p}.bq"] = sd[f"{hp}.self_attn.q_proj.bias"]
            w[f"{p}.bk"] = sd[f"{hp}.self_attn.k_proj.bias"]
            w[f"{p}.bv"] = sd[f"{hp}.self_attn.v_proj.bias"]
        w[f"{p}.wo"] = sd[f"{hp}.self_attn.o_proj.weight"]
        w[f"{p}.rms_ffn"] = sd[f"{hp}.post_attention_layernorm.weight"]
        w[f"{p}.w1"] = sd[f"{hp}.mlp.gate_proj.weight"]
        w[f"{p}.w2"] = sd[f"{hp}.mlp.down_proj.weight"]
        w[f"{p}.w3"] = sd[f"{hp}.mlp.up_proj.weight"]

    cfg = dict(
        name=model_dir.name,
        family="qwen2",
        dim=int(meta["hidden_size"]),
        hidden_dim=int(meta["intermediate_size"]),
        n_layers=n_layers,
        n_heads=int(meta["num_attention_heads"]),
        n_kv_heads=int(meta["num_key_value_heads"]),
        vocab_size=int(meta["vocab_size"]),
        seq_len=int(meta.get("max_position_embeddings", 32768)),
        rms_eps=float(meta.get("rms_norm_eps", 1e-6)),
        rope_theta=float(meta.get("rope_theta", 1000000.0)),
        rope_interleaved=False,
    )
    return cfg, w


def load_qwen2_tokenizer(model_dir: Path):
    """Load Qwen2 tokenizer robustly even on transformers 4.39.1."""
    from transformers import Qwen2Tokenizer  # type: ignore

    return Qwen2Tokenizer(
        vocab_file=str(model_dir / "vocab.json"),
        merges_file=str(model_dir / "merges.txt"),
    )


# =============================================================================
# 4. Benchmarks: Long-Context Perplexity & Needle-in-a-Haystack Passkey Retrieval
# =============================================================================
def eval_longctx_perplexity(
    runner: GroqGpuTransformer,
    token_stream: List[int],
    context_lengths: List[int],
    modes: List[str],
    num_windows: int = 2,
) -> Dict[str, object]:
    """Streaming GPU-chunked PPL, Top-1/Top-5 & Cosine evaluator (< 50 MB host RAM even at L=8,192, V=151K!)."""
    results: Dict[str, object] = {}
    ref_lm_w_gpu = runner.raw_weights["lm_head"].to(device=runner.device, dtype=runner.dtype)
    eval_chunk = 512

    for L in context_lengths:
        if L > int(runner.cfg["seq_len"]) or len(token_stream) < L + 1:
            continue
        windows = []
        stride = max(1, (len(token_stream) - L - 1) // max(1, num_windows))
        for wi in range(num_windows):
            s = wi * stride
            if s + L <= len(token_stream):
                windows.append(torch.tensor(token_stream[s : s + L], dtype=torch.long))
        if not windows:
            continue

        ref_h_list: List[torch.Tensor] = []
        len_res: Dict[str, object] = {"context_len": L, "windows": len(windows), "tokens_evaluated": sum(w.numel() - 1 for w in windows), "modes": {}}

        for mode in modes:
            t0 = time.time()
            runner.set_mode(mode)
            cur_lm_w = runner.active_weights["lm_head"]
            total_nll = 0.0
            total_toks = 0
            top1_ok = 0
            top5_ok = 0
            cos_sum = 0.0
            mae_sum = 0.0
            cur_h_list: List[torch.Tensor] = []

            for wi, w_ids in enumerate(windows):
                h_fin = runner.forward_hidden(w_ids)  # (L, dim) on GPU
                tgt_all = w_ids[1:].to(runner.device)
                n_pred = int(tgt_all.numel())
                if mode == "fp_ref":
                    cur_h_list.append(h_fin[:-1].cpu())  # Tiny (~12-24 MB) on CPU!

                for s0 in range(0, n_pred, eval_chunk):
                    s1 = min(n_pred, s0 + eval_chunk)
                    pred = runner._linear(h_fin[s0:s1], cur_lm_w).float()
                    tgt = tgt_all[s0:s1]
                    total_nll += float(F.cross_entropy(pred, tgt, reduction="sum").item())
                    total_toks += int(tgt.numel())

                    if mode != "fp_ref":
                        ref_hc = ref_h_list[wi][s0:s1].to(runner.device)
                        ref_p = F.linear(ref_hc, ref_lm_w_gpu).float()
                        ref_top1 = ref_p.argmax(dim=-1)
                        cur_top1 = pred.argmax(dim=-1)
                        top1_ok += int((ref_top1 == cur_top1).sum().item())
                        cur_top5 = pred.topk(5, dim=-1).indices
                        top5_ok += int((cur_top5 == ref_top1.unsqueeze(-1)).any(dim=-1).sum().item())
                        cos_sum += float(F.cosine_similarity(ref_p, pred, dim=-1).sum().item())
                        mae_sum += float((ref_p - pred).abs().mean().item()) * (s1 - s0)

            if mode == "fp_ref":
                ref_h_list = cur_h_list
            ppl = math.exp(total_nll / max(1, total_toks))
            dt = time.time() - t0
            entry: Dict[str, object] = {
                "ppl": round(ppl, 4),
                "wall_sec": round(dt, 2),
                "vram_peak_mb": round(torch.cuda.max_memory_allocated() / (1024 * 1024), 1),
            }
            if mode != "fp_ref":
                ref_ppl = float(len_res["modes"]["fp_ref"]["ppl"])
                entry["delta_ppl"] = round(ppl - ref_ppl, 4)
                entry["rel_ppl_overhead_pct"] = round(((ppl - ref_ppl) / max(1e-9, ref_ppl)) * 100.0, 3)
                entry["top1_agree_pct"] = round(top1_ok * 100.0 / max(1, total_toks), 2)
                entry["top5_agree_pct"] = round(top5_ok * 100.0 / max(1, total_toks), 2)
                entry["logit_cosine"] = round(cos_sum / max(1, total_toks), 6)
                entry["logit_mae"] = round(mae_sum / max(1, total_toks), 5)
            len_res["modes"][mode] = entry
            print(
                f"  [{runner.cfg['name']} L={L:4d}] {mode:20s}: PPL={ppl:8.4f}"
                + ("" if mode == "fp_ref" else f" (dPPL={entry['delta_ppl']:+.4f}, {entry['rel_ppl_overhead_pct']:+.2f}%, Top1={entry['top1_agree_pct']:.1f}%, Cos={entry['logit_cosine']:.5f})")
                + f" [{dt:.1f}s]",
                flush=True,
            )
        results[str(L)] = len_res
    del ref_lm_w_gpu
    torch.cuda.empty_cache()
    return results


def eval_needle_in_haystack(
    runner: GroqGpuTransformer,
    tokenizer,
    haystack_text: str,
    context_lengths: List[int],
    modes: List[str],
    depths: Tuple[float, ...] = (0.15, 0.50, 0.85),
) -> Dict[str, object]:
    """Passkey Needle-in-a-Haystack retrieval across L=512..8,192 x 3 depths on real Qwen2.5 weights."""
    hay_ids = tokenizer.encode(haystack_text)
    if len(hay_ids) < max(context_lengths) + 256:
        hay_ids = hay_ids * ((max(context_lengths) + 512) // max(1, len(hay_ids)) + 1)

    header_ids = tokenizer.encode("Below is a long reference document containing a hidden secret access code. Read it carefully.\n\n")
    passkeys = ["73914", "58206", "41983", "62475", "85129", "39461", "90742", "26518", "14839", "53097", "81624", "47295", "69318", "20584", "94176"]
    report: Dict[str, object] = {"lengths": context_lengths, "depths": list(depths), "by_mode": {}}

    for mode in modes:
        runner.set_mode(mode)
        hits = 0
        total = 0
        details = []
        pk_idx = 0
        for L in context_lengths:
            for depth in depths:
                code = passkeys[pk_idx % len(passkeys)]
                pk_idx += 1
                needle_ids = tokenizer.encode(f"\n\n[IMPORTANT RECORD] The secret access code is {code}. Remember this exact number: {code}.\n\n")
                query_ids = tokenizer.encode("\n\nQuestion: What is the secret access code mentioned in the document above?\nAnswer: The secret access code is ")
                budget = max(32, L - len(header_ids) - len(needle_ids) - len(query_ids))
                pre_len = int(budget * depth)
                post_len = budget - pre_len
                prompt_ids = header_ids + hay_ids[:pre_len] + needle_ids + hay_ids[pre_len : pre_len + post_len] + query_ids
                gen_ids = runner.greedy_generate(prompt_ids, max_new_tokens=10)
                gen_txt = tokenizer.decode(gen_ids)
                matched = code in gen_txt
                hits += int(matched)
                total += 1
                details.append(dict(L=L, depth=depth, code=code, generated=gen_txt.strip()[:24], hit=matched))
        acc = round(hits * 100.0 / max(1, total), 2)
        report["by_mode"][mode] = dict(hits=hits, total=total, accuracy_pct=acc, details=details)
        print(f"  [NIAH {runner.cfg['name']}] {mode:20s}: {hits}/{total} ({acc:.1f}%)", flush=True)
    return report


def main() -> None:
    ap = argparse.ArgumentParser(description="Groq Multi-Scale & Long-Context GPU Hardware-Accurate Evaluator")
    ap.add_argument("--models-dir", type=Path, required=True)
    ap.add_argument("--stories260k-dir", type=Path, required=True)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--only-models", type=str, default="", help="Comma-separated filter e.g. qwen2.5-1.5b")
    ap.add_argument("--modes", type=str, default="", help="Comma-separated mode list override")
    args = ap.parse_args()

    only_set = {s.strip() for s in args.only_models.split(",") if s.strip()}
    device = torch.device("cuda:0" if torch.cuda.is_available() else "cpu")
    print(f"Running on device={device} ({torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'CPU'})", flush=True)

    modes = [s.strip() for s in args.modes.split(",") if s.strip()] if args.modes else [
        "fp_ref", "groq_w8a8", "groq_w8a8_mxint8kv", "groq_w8a8_mxfp8kv",
        "groq_w8a8_kint8v4", "groq_w8a8_nvfp4kv", "groq_nvfp4w_mxint8kv",
    ]
    tinystories_txt = (args.stories260k_dir / "TinyStories-valid.txt").read_text(encoding="utf-8", errors="ignore")
    # Concatenate stories into continuous long text for long-context PPL
    ts_clean = "\n\n".join(s.strip() for s in tinystories_txt.split("<|endoftext|>")[:40] if len(s.strip()) > 60)
    wikitext_txt = (args.models_dir / "wikitext2_test.txt").read_text(encoding="utf-8", errors="ignore")

    summary: Dict[str, object] = {"device": str(device), "models": {}}

    # ---- 1. Llama2.c family: Stories260K -> Stories15M -> Stories110M ----
    import sentencepiece as spm  # type: ignore

    llama_specs = [
        ("stories260K", args.stories260k_dir / "stories260K.bin", args.stories260k_dir / "tok512.model", [128, 256, 512], 4),
        ("stories15M", args.models_dir / "stories15M.bin", args.models_dir / "llama2_tokenizer.model", [128, 256], 4),
        ("stories110M", args.models_dir / "stories110M.bin", args.models_dir / "llama2_tokenizer.model", [128, 256, 512, 1024], 3),
    ]
    for label, bin_p, tok_p, ctx_lens, nwin in llama_specs:
        if only_set and label not in only_set:
            continue
        if not bin_p.is_file():
            print(f"[SKIP] Missing {bin_p}", flush=True)
            continue
        print(f"\n=== Evaluating {label} ({bin_p.name}) ===", flush=True)
        cfg, w = load_llama2c_for_gpu(bin_p)
        sp = spm.SentencePieceProcessor()
        sp.load(str(tok_p))
        tok_ids = [sp.bos_id()] + list(sp.encode(ts_clean[:80000]))
        runner = GroqGpuTransformer(cfg, w, dtype=torch.float32, device=device)
        ppl_res = eval_longctx_perplexity(runner, tok_ids, ctx_lens, modes, num_windows=nwin)
        summary["models"][label] = dict(config=cfg, corpus="TinyStories-valid", perplexity=ppl_res)
        del runner, w
        gc.collect()
        torch.cuda.empty_cache()

    # ---- 2. Modern Long-Context Qwen2.5 Family: 0.5B (494M) & 1.5B (1.54B) up to L=8,192! ----
    qwen_specs = [
        ("qwen2.5-0.5b", args.models_dir / "qwen2.5-0.5b", torch.float16, [256, 512, 1024, 2048, 4096, 8192], [512, 1024, 2048, 4096, 8192]),
        ("qwen2.5-1.5b", args.models_dir / "qwen2.5-1.5b", torch.float16, [256, 512, 1024, 2048, 4096, 8192], [512, 1024, 2048, 4096, 8192]),
    ]
    for label, mdir, dt, ppl_lens, niah_lens in qwen_specs:
        if only_set and label not in only_set:
            continue
        if not (mdir / "model.safetensors").is_file():
            print(f"[SKIP] Missing {mdir}", flush=True)
            continue
        print(f"\n=== Evaluating {label} ({mdir}) dtype={dt} ===", flush=True)
        cfg, w = load_qwen2_safetensors(mdir)
        tok = load_qwen2_tokenizer(mdir)
        wiki_ids = tok.encode(wikitext_txt[:200000])
        runner = GroqGpuTransformer(cfg, w, dtype=dt, device=device)
        ppl_res = eval_longctx_perplexity(runner, wiki_ids, ppl_lens, modes, num_windows=2)
        niah_res = eval_needle_in_haystack(runner, tok, wikitext_txt[:200000], niah_lens, modes)
        summary["models"][label] = dict(config=cfg, corpus="WikiText-2-test", perplexity=ppl_res, needle_in_haystack=niah_res)
        del runner, w
        gc.collect()
        torch.cuda.empty_cache()

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"\nSAVED full GPU multi-scale & long-context report -> {args.out}", flush=True)


if __name__ == "__main__":
    main()
