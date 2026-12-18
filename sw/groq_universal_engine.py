#!/usr/bin/env python3
"""
Groq LPU / LPX Universal Autoregressive Inference Engine & Real-Corpus Perplexity Evaluator.

Unifies:
  1. Dynamic `llama2.c` model loading (works with Stories260K, Stories15M, or any
     Llama-architecture checkpoint without hardcoded layer/hidden/vocab shapes).
  2. Dual execution paths:
       - `hw_fixed`: Bit-exact Groq hardware W8A8/Q12 fixed-point model matching
         the RTL pipeline (RMSNorm, per-channel INT8 GEMM, Q15 RoPE, GQA KV-Cache,
         Q16 LUT Softmax, Q16 LUT SwiGLU, LM Head).
       - `fp32`: Independent FP32 reference teacher for real-time accuracy auditing.
  3. Streaming token generation (`stream_generate`) with Greedy / Temperature /
     Top-K / Top-P sampling, calibrated hardware cycle accounting, and KV caching.
  4. Real validation corpus Perplexity (PPL) benchmark (`evaluate_perplexity`)
     measuring FP32 vs. Groq HW W8A8 PPL, ΔPPL, Top-1/Top-5 agreement & Logit MAE.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import struct
import sys
from typing import Dict, Generator, List, Optional, Tuple
import numpy as np

REPO = Path(__file__).resolve().parents[1]
if str(REPO) not in sys.path:
    sys.path.insert(0, str(REPO))

from sw.groq_driver import GroqLpuDeviceDriver
from sw.groq_runtime import UniversalLlamaConfig

# Hardware-matched Q16 exponential & sigmoid lookup tables (matches rtl/groq_story_decode.sv)
_EXPO_LUT = np.rint(np.exp(-np.arange(512) / 32.0) * 65536.0).astype(np.int64)
_SIG_LUT = np.rint((1.0 / (1.0 + np.exp(-(np.arange(513) - 256.0) / 32.0))) * 65536.0).astype(np.int64)


def _rnd(v: np.ndarray, d: object) -> np.ndarray:
    v = np.asarray(v, dtype=np.int64)
    d_arr = np.asarray(d, dtype=np.int64)
    half = d_arr // 2
    return np.where(v < 0, -((-v + half) // d_arr), (v + half) // d_arr)


def _fixed_q12(arr: np.ndarray) -> np.ndarray:
    return np.rint(arr.astype(np.float64) * 4096.0).astype(np.int64)


def _per_channel_int8(w_fp: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
    w = w_fp.astype(np.float64)
    mx = np.maximum(np.abs(w).max(axis=1), 1e-8)
    wq = np.clip(np.rint(w * 127.0 / mx[:, None]), -127, 127).astype(np.int64)
    scale_q24 = np.rint(mx * (1 << 24) / 127.0).astype(np.int64)
    return wq, scale_q24


def _hw_rmsnorm(x: np.ndarray, gamma_q12: np.ndarray) -> np.ndarray:
    # x: (dim,) int64 Q12 -> normalized Q12
    mean_sq = int(np.sum(x * x)) // len(x)
    denom = max(1, int(math.isqrt(mean_sq + 168)))
    return _rnd(x * gamma_q12, denom)


def _hw_linear(h_q12: np.ndarray, wq: np.ndarray, scale_q24: np.ndarray) -> np.ndarray:
    peak = max(1, int(np.abs(h_q12).max()))
    hq = _rnd(h_q12 * 127, peak)
    dots = wq @ hq  # (out_dim,) int64
    return _rnd(dots * peak * scale_q24, 127 * (1 << 24))


def sample_next_token(
    logits: np.ndarray,
    temperature: float = 0.0,
    top_k: int = 0,
    top_p: float = 1.0,
    rng: Optional[np.random.Generator] = None,
) -> int:
    if temperature <= 0.0:
        return int(np.argmax(logits))
    scaled = logits.astype(np.float64) / float(temperature)
    scaled -= np.max(scaled)
    if 0 < top_k < len(scaled):
        keep_idx = np.argpartition(scaled, -top_k)[-top_k:]
        masked = np.full(len(scaled), -np.inf, dtype=np.float64)
        masked[keep_idx] = scaled[keep_idx]
        scaled = masked
    probs = np.exp(scaled)
    probs /= np.sum(probs)
    if 0.0 < top_p < 1.0:
        order = np.argsort(-probs)
        cdf = np.cumsum(probs[order])
        keep = order[cdf <= top_p]
        if len(keep) == 0:
            keep = order[:1]
        elif len(keep) < len(order):
            keep = np.append(keep, order[len(keep)])
        filt = np.zeros_like(probs)
        filt[keep] = probs[keep]
        probs = filt / np.sum(filt)
    gen = rng if rng is not None else np.random.default_rng(0)
    return int(gen.choice(len(probs), p=probs))


class SimpleByteFallbackTokenizer:
    """Fallback tokenizer when SentencePiece .model is not supplied (keeps server runnable)."""

    def bos_id(self) -> int:
        return 1

    def eos_id(self) -> int:
        return 2

    def encode(self, text: str) -> List[int]:
        return [min(255, b) for b in text.encode("utf-8", errors="ignore")]

    def decode(self, ids: List[int]) -> str:
        return bytes(i for i in ids if 0 <= i < 256).decode("utf-8", errors="ignore")


class UniversalGroqInferenceEngine:
    """Universal hardware-accurate + FP32-teacher Llama/Stories inference engine."""

    def __init__(
        self,
        checkpoint_path: Path,
        tokenizer_path: Optional[Path] = None,
        driver: Optional[GroqLpuDeviceDriver] = None,
    ) -> None:
        self.checkpoint_path = Path(checkpoint_path)
        self.driver = driver if driver is not None else GroqLpuDeviceDriver()
        if not self.driver._post_passed:
            self.driver.post_and_init()

        raw = self.checkpoint_path.read_bytes()
        dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_raw, seq_len = struct.unpack("<7i", raw[:28])
        shared = vocab_raw > 0
        vocab_size = abs(vocab_raw)
        self.cfg = UniversalLlamaConfig(
            name=self.checkpoint_path.stem,
            dim=dim,
            hidden_dim=hidden_dim,
            n_layers=n_layers,
            n_heads=n_heads,
            n_kv_heads=n_kv_heads,
            vocab_size=vocab_size,
            seq_len=seq_len,
            shared_weights=shared,
        )

        # Load tokenizer (SentencePiece if available)
        if tokenizer_path is not None and Path(tokenizer_path).is_file():
            import sentencepiece as spm  # type: ignore

            sp = spm.SentencePieceProcessor()
            sp.load(str(tokenizer_path))
            self.tok = sp
        else:
            cand = self.checkpoint_path.parent / "tok512.model"
            if cand.is_file():
                import sentencepiece as spm  # type: ignore

                sp = spm.SentencePieceProcessor()
                sp.load(str(cand))
                self.tok = sp
            else:
                self.tok = SimpleByteFallbackTokenizer()

        arr = np.frombuffer(raw, dtype=np.float32, offset=28)
        off = 0

        def take(shape: Tuple[int, ...]) -> np.ndarray:
            nonlocal off
            n = int(np.prod(shape))
            out = arr[off : off + n].reshape(shape).copy()
            off += n
            return out

        self.emb_fp = take((vocab_size, dim)).astype(np.float64)
        rms_att_fp = take((n_layers, dim)).astype(np.float64)
        wq_fp = take((n_layers, dim, dim)).astype(np.float64)
        wk_fp = take((n_layers, self.cfg.kv_dim, dim)).astype(np.float64)
        wv_fp = take((n_layers, self.cfg.kv_dim, dim)).astype(np.float64)
        wo_fp = take((n_layers, dim, dim)).astype(np.float64)
        rms_ffn_fp = take((n_layers, dim)).astype(np.float64)
        w1_fp = take((n_layers, hidden_dim, dim)).astype(np.float64)
        w2_fp = take((n_layers, dim, hidden_dim)).astype(np.float64)
        w3_fp = take((n_layers, hidden_dim, dim)).astype(np.float64)
        self.rms_final_fp = take((dim,)).astype(np.float64)
        if not shared and off + vocab_size * dim <= len(arr):
            self.head_fp = take((vocab_size, dim)).astype(np.float64)
        else:
            self.head_fp = self.emb_fp

        # RoPE cos/sin tables (both FP64 & hardware Q15)
        hd = self.cfg.head_dim
        half_hd = hd // 2
        freqs = 10000.0 ** (-np.arange(half_hd, dtype=np.float64) / float(half_hd))
        angles = np.arange(seq_len, dtype=np.float64)[:, None] * freqs[None, :]
        self.cos_fp = np.cos(angles)
        self.sin_fp = np.sin(angles)
        self.cos_q15 = np.rint(self.cos_fp * 32768.0).astype(np.int64)
        self.sin_q15 = np.rint(self.sin_fp * 32768.0).astype(np.int64)

        # Hardware fixed-point quantized parameter tables
        self.emb_q12 = _fixed_q12(self.emb_fp)
        self.rms_final_q12 = _fixed_q12(self.rms_final_fp)
        self.head_scale = float(np.max(np.abs(self.head_fp)))
        self.head_int8 = np.clip(np.rint(self.head_fp * 127.0 / max(1e-8, self.head_scale)), -127, 127).astype(np.int64)

        self.fp_layers = []
        self.hw_layers = []
        for l in range(n_layers):
            self.fp_layers.append(
                dict(
                    rms_att=rms_att_fp[l],
                    wq=wq_fp[l],
                    wk=wk_fp[l],
                    wv=wv_fp[l],
                    wo=wo_fp[l],
                    rms_ffn=rms_ffn_fp[l],
                    w1=w1_fp[l],
                    w2=w2_fp[l],
                    w3=w3_fp[l],
                )
            )
            qkv_fp = np.concatenate([wq_fp[l], wk_fp[l], wv_fp[l]], axis=0)
            ff_fp = np.concatenate([w1_fp[l], w3_fp[l]], axis=0)
            self.hw_layers.append(
                dict(
                    att_gamma=_fixed_q12(rms_att_fp[l]),
                    ff_gamma=_fixed_q12(rms_ffn_fp[l]),
                    qkv=_per_channel_int8(qkv_fp),
                    o=_per_channel_int8(wo_fp[l]),
                    ff=_per_channel_int8(ff_fp),
                    down=_per_channel_int8(w2_fp[l]),
                )
            )

        # Calibrated cycle slope (exact measured lowlat_pool 1-user: 3363.5 cyc/tok for Stories260K)
        self.cycles_per_token_1u = max(
            1000,
            int(round(3363.5 * (self.cfg.total_params / 260_000.0))),
        )

    def _apply_rope_hw(self, vec_q12: np.ndarray, n_heads: int, pos: int) -> np.ndarray:
        hd = self.cfg.head_dim
        pairs = vec_q12.reshape(n_heads, hd // 2, 2)
        u = pairs[:, :, 0]
        v = pairs[:, :, 1]
        co = self.cos_q15[pos][None, :]
        si = self.sin_q15[pos][None, :]
        out_u = _rnd(u * co - v * si, 32768)
        out_v = _rnd(u * si + v * co, 32768)
        return np.stack((out_u, out_v), axis=-1).reshape(-1)

    def _apply_rope_fp(self, vec_fp: np.ndarray, n_heads: int, pos: int) -> np.ndarray:
        hd = self.cfg.head_dim
        pairs = vec_fp.reshape(n_heads, hd // 2, 2)
        u = pairs[:, :, 0]
        v = pairs[:, :, 1]
        co = self.cos_fp[pos][None, :]
        si = self.sin_fp[pos][None, :]
        return np.stack((u * co - v * si, u * si + v * co), axis=-1).reshape(-1)

    def decode_step_hw(
        self, token_id: int, pos: int, kv_cache: List[Tuple[List[np.ndarray], List[np.ndarray]]]
    ) -> Tuple[np.ndarray, np.ndarray]:
        """Bit-exact Groq hardware W8A8/Q12 decode step for arbitrary Llama dimensions."""
        cfg = self.cfg
        hd = cfg.head_dim
        gqa_rep = cfg.n_heads // cfg.n_kv_heads
        inv_sqrt_hd_scale = int(round((1.0 / math.sqrt(hd)) * 32768.0))  # Q15 (11585 for hd=8)

        x = self.emb_q12[token_id].copy()
        for l, lw in enumerate(self.hw_layers):
            h = _hw_rmsnorm(x, lw["att_gamma"])
            qkv = _hw_linear(h, lw["qkv"][0], lw["qkv"][1])
            q = self._apply_rope_hw(qkv[: cfg.dim], cfg.n_heads, pos).reshape(cfg.n_heads, hd)
            k = self._apply_rope_hw(qkv[cfg.dim : cfg.dim + cfg.kv_dim], cfg.n_kv_heads, pos).reshape(cfg.n_kv_heads, hd)
            v = qkv[cfg.dim + cfg.kv_dim :].reshape(cfg.n_kv_heads, hd)

            k_list, v_list = kv_cache[l]
            k_list.append(k)
            v_list.append(v)
            k_all = np.repeat(np.stack(k_list, axis=0), gqa_rep, axis=1)  # (T, H, hd)
            v_all = np.repeat(np.stack(v_list, axis=0), gqa_rep, axis=1)

            scores = np.einsum("hd,thd->ht", q, k_all)  # (H, T)
            idx = _rnd((scores.max(axis=1, keepdims=True) - scores) * inv_sqrt_hd_scale, 1 << 34)
            att = np.where(idx < 512, _EXPO_LUT[np.clip(idx, 0, 511)], 0)
            denom = np.maximum(1, att.sum(axis=1, keepdims=True))
            ctx = _rnd(np.einsum("ht,thd->hd", att, v_all), denom).reshape(cfg.dim)
            x = x + _hw_linear(ctx, lw["o"][0], lw["o"][1])

            h2 = _hw_rmsnorm(x, lw["ff_gamma"])
            both = _hw_linear(h2, lw["ff"][0], lw["ff"][1])
            gate = both[: cfg.hidden_dim]
            up = both[cfg.hidden_dim :]
            idx_g = _rnd(gate, 128) + 256
            sig_v = np.where(idx_g < 0, 0, np.where(idx_g > 512, 65536, _SIG_LUT[np.clip(idx_g, 0, 512)]))
            act = _rnd(_rnd(gate * sig_v, 65536) * up, 4096)
            x = x + _hw_linear(act, lw["down"][0], lw["down"][1])

        h_fin = _hw_rmsnorm(x, self.rms_final_q12)
        peak = max(1, int(np.abs(h_fin).max()))
        raw_logits = self.head_int8 @ _rnd(h_fin * 127, peak)
        fp_logits = raw_logits.astype(np.float64) * peak * self.head_scale / (4096.0 * 127.0 * 127.0)
        self.driver.record_execution(self.cycles_per_token_1u)
        return raw_logits, fp_logits

    def decode_step_fp32(
        self, token_id: int, pos: int, kv_cache: List[Tuple[List[np.ndarray], List[np.ndarray]]]
    ) -> np.ndarray:
        """Independent FP64/FP32 teacher decode step for exact perplexity & accuracy comparison."""
        cfg = self.cfg
        hd = cfg.head_dim
        gqa_rep = cfg.n_heads // cfg.n_kv_heads
        inv_sqrt_hd = 1.0 / math.sqrt(hd)

        x = self.emb_fp[token_id].copy()
        for l, lw in enumerate(self.fp_layers):
            h = x * (lw["rms_att"] / math.sqrt(float(np.mean(x * x)) + 1e-5))
            q = self._apply_rope_fp(lw["wq"] @ h, cfg.n_heads, pos).reshape(cfg.n_heads, hd)
            k = self._apply_rope_fp(lw["wk"] @ h, cfg.n_kv_heads, pos).reshape(cfg.n_kv_heads, hd)
            v = (lw["wv"] @ h).reshape(cfg.n_kv_heads, hd)

            k_list, v_list = kv_cache[l]
            k_list.append(k)
            v_list.append(v)
            k_all = np.repeat(np.stack(k_list, axis=0), gqa_rep, axis=1)
            v_all = np.repeat(np.stack(v_list, axis=0), gqa_rep, axis=1)

            sc = np.einsum("hd,thd->ht", q, k_all) * inv_sqrt_hd
            sc -= sc.max(axis=1, keepdims=True)
            ex = np.exp(sc)
            att = ex / np.sum(ex, axis=1, keepdims=True)
            ctx = np.einsum("ht,thd->hd", att, v_all).reshape(cfg.dim)
            x = x + (lw["wo"] @ ctx)

            h2 = x * (lw["rms_ffn"] / math.sqrt(float(np.mean(x * x)) + 1e-5))
            gate = lw["w1"] @ h2
            up = lw["w3"] @ h2
            silu = gate / (1.0 + np.exp(-np.clip(gate, -40.0, 40.0)))
            x = x + (lw["w2"] @ (silu * up))

        h_fin = x * (self.rms_final_fp / math.sqrt(float(np.mean(x * x)) + 1e-5))
        return self.head_fp @ h_fin

    def stream_generate(
        self,
        prompt: str,
        max_new_tokens: int = 64,
        temperature: float = 0.0,
        top_k: int = 20,
        top_p: float = 0.9,
        seed: int = 42,
        stop_on_eos: bool = True,
    ) -> Generator[Dict[str, object], None, None]:
        """Yield generated tokens one by one with calibrated hardware cycle telemetry."""
        ids = [self.tok.bos_id()] + list(self.tok.encode(prompt))
        kv_cache: List[Tuple[List[np.ndarray], List[np.ndarray]]] = [([], []) for _ in range(self.cfg.n_layers)]
        rng = np.random.default_rng(seed)

        fp_logits = np.zeros(self.cfg.vocab_size, dtype=np.float64)
        for pos, tid in enumerate(ids):
            if pos >= self.cfg.seq_len:
                break
            _, fp_logits = self.decode_step_hw(tid, pos, kv_cache)

        prev_text = self.tok.decode(ids)
        prompt_cycles = len(ids) * self.cycles_per_token_1u
        for step in range(max_new_tokens):
            if len(ids) >= self.cfg.seq_len:
                break
            nxt = sample_next_token(fp_logits, temperature=temperature, top_k=top_k, top_p=top_p, rng=rng)
            ids.append(nxt)
            full_text = self.tok.decode(ids)
            delta_text = full_text[len(prev_text) :]
            prev_text = full_text
            yield dict(
                step=step,
                token_id=nxt,
                token_text=delta_text,
                hw_cycles=(prompt_cycles if step == 0 else self.cycles_per_token_1u),
                is_eos=(stop_on_eos and nxt == self.tok.eos_id()),
            )
            if stop_on_eos and nxt == self.tok.eos_id():
                break
            _, fp_logits = self.decode_step_hw(nxt, len(ids) - 1, kv_cache)

    def evaluate_perplexity(self, corpus_path: Path, max_stories: int = 8, max_seq_len: int = 128) -> Dict[str, object]:
        """Measure true FP32 Teacher vs. Groq HW W8A8/Q12 Perplexity on real validation text."""
        text = corpus_path.read_text(encoding="utf-8", errors="ignore")
        stories = [s.strip() for s in text.split("<|endoftext|>") if len(s.strip()) > 40][:max_stories]
        if not stories:
            stories = [text[:4096]]

        nll_fp32 = 0.0
        nll_hw = 0.0
        n_tokens = 0
        top1_matches = 0
        top5_matches = 0
        logit_abs_err = 0.0
        logit_count = 0
        cos_sum = 0.0

        for st in stories:
            ids = ([self.tok.bos_id()] + list(self.tok.encode(st)))[: min(max_seq_len, self.cfg.seq_len)]
            if len(ids) < 4:
                continue
            kv_hw: List[Tuple[List[np.ndarray], List[np.ndarray]]] = [([], []) for _ in range(self.cfg.n_layers)]
            kv_fp: List[Tuple[List[np.ndarray], List[np.ndarray]]] = [([], []) for _ in range(self.cfg.n_layers)]
            for pos in range(len(ids) - 1):
                cur_id = ids[pos]
                tgt_id = ids[pos + 1]
                _, hw_l = self.decode_step_hw(cur_id, pos, kv_hw)
                fp_l = self.decode_step_fp32(cur_id, pos, kv_fp)

                # Log-softmax NLL for FP32 and HW W8A8
                fp_shift = fp_l - np.max(fp_l)
                hw_shift = hw_l - np.max(hw_l)
                nll_fp32 -= float(fp_shift[tgt_id] - np.log(np.sum(np.exp(fp_shift))))
                nll_hw -= float(hw_shift[tgt_id] - np.log(np.sum(np.exp(hw_shift))))
                n_tokens += 1

                if int(np.argmax(fp_l)) == int(np.argmax(hw_l)):
                    top1_matches += 1
                fp_top1 = int(np.argmax(fp_l))
                hw_top5 = np.argpartition(hw_l, -5)[-5:]
                if fp_top1 in hw_top5:
                    top5_matches += 1

                logit_abs_err += float(np.sum(np.abs(fp_l - hw_l)))
                logit_count += len(fp_l)
                denom = float(np.linalg.norm(fp_l) * np.linalg.norm(hw_l))
                cos_sum += float(np.dot(fp_l, hw_l) / denom) if denom > 1e-12 else 1.0

        ppl_fp32 = math.exp(nll_fp32 / max(1, n_tokens))
        ppl_hw = math.exp(nll_hw / max(1, n_tokens))
        return dict(
            model=self.cfg.name,
            corpus=str(corpus_path.name),
            stories_evaluated=len(stories),
            tokens_evaluated=n_tokens,
            fp32_perplexity=round(ppl_fp32, 4),
            groq_hw_w8a8_perplexity=round(ppl_hw, 4),
            delta_ppl=round(ppl_hw - ppl_fp32, 4),
            relative_ppl_overhead_pct=round(((ppl_hw - ppl_fp32) / max(1e-9, ppl_fp32)) * 100.0, 3),
            top1_agreement_pct=round(top1_matches * 100.0 / max(1, n_tokens), 2),
            top5_agreement_pct=round(top5_matches * 100.0 / max(1, n_tokens), 2),
            logit_mae=round(logit_abs_err / max(1, logit_count), 6),
            logit_cosine_sim=round(cos_sum / max(1, n_tokens), 6),
        )


def main() -> None:
    ap = argparse.ArgumentParser(description="Groq LPU Universal Inference & Perplexity Evaluator")
    ap.add_argument("--checkpoint", type=Path, default=None)
    ap.add_argument("--tokenizer", type=Path, default=None)
    ap.add_argument("--eval-ppl", type=Path, default=None, help="Path to validation text corpus (e.g. TinyStories-valid.txt)")
    ap.add_argument("--stories", type=int, default=8)
    ap.add_argument("--prompt", type=str, default="Once upon a time, there was a little girl named Lily.")
    ap.add_argument("--max-tokens", type=int, default=48)
    ap.add_argument("--out", type=Path, default=None)
    args = ap.parse_args()

    ckpt = args.checkpoint
    if ckpt is None:
        ckpt = Path(os.environ["STORIES_MODEL"]) / "stories260K.bin"
    eng = UniversalGroqInferenceEngine(ckpt, tokenizer_path=args.tokenizer)

    report: Dict[str, object] = {"model": eng.cfg.__dict__}
    toks = list(eng.stream_generate(args.prompt, max_new_tokens=args.max_tokens, temperature=0.0))
    report["sample_generation"] = dict(
        prompt=args.prompt,
        generated_tokens=len(toks),
        output_text="".join(str(t["token_text"]) for t in toks),
    )
    if args.eval_ppl is not None and args.eval_ppl.is_file():
        report["perplexity_audit"] = eng.evaluate_perplexity(args.eval_ppl, max_stories=args.stories)
    report["device_telemetry"] = eng.driver.telemetry().__dict__

    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
