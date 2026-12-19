#!/usr/bin/env python3
"""Post-VCS scientific verifier for `fwht_kv_commercial`:
Verifies exact RTL outputs of `groq_fwht16_bf16_rotator -> groq_c2c_kv_quant_rx_engine`
on real Qwen2.5-1.5B Layer-0 (+-316 outlier) & Layer-4 (normal) Key tensors."""
from __future__ import annotations

import json
import math
from pathlib import Path
import struct
import sys
import numpy as np


def _h16() -> np.ndarray:
    H = np.array([[1.0]], dtype=np.float64)
    while H.shape[0] < 16:
        H = np.block([[H, H], [H, -H]])
    return H / 4.0


def unpack_bf16_vec(lo_hex: str, hi_hex: str) -> np.ndarray:
    raw = (int(hi_hex, 16) << 128) | int(lo_hex, 16)
    out = np.zeros(16, dtype=np.float64)
    for i in range(16):
        u16 = (raw >> (16 * i)) & 0xFFFF
        out[i] = struct.unpack("<f", struct.pack("<I", u16 << 16))[0]
    return out


def dequant_rtl(qmode: int, mxint8: int, autoprom_o: int, scale_e8m0: int, qvec_hex: str) -> np.ndarray:
    raw = int(qvec_hex, 16)
    out = np.zeros(16, dtype=np.float64)
    if (qmode in (0, 1) and mxint8 == 1) or (qmode == 2 and autoprom_o == 1):
        step = 2.0 ** (scale_e8m0 - 127 - 7)
        for i in range(16):
            b = (raw >> (8 * i)) & 0xFF
            sv = b - 256 if (b & 0x80) else b
            out[i] = float(sv) * step
    elif qmode in (0, 1):
        for i in range(16):
            b = (raw >> (8 * i)) & 0xFF
            s = -1.0 if (b & 0x80) else 1.0
            e4 = (b >> 3) & 0xF
            m3 = b & 0x7
            out[i] = 0.0 if e4 == 0 else s * (1.0 + m3 / 8.0) * (2.0 ** (e4 + scale_e8m0 - 127))
    else:
        for i in range(16):
            n = (raw >> (4 * i)) & 0xF
            s = -1.0 if (n & 0x8) else 1.0
            e2 = (n >> 1) & 0x3
            m1 = n & 0x1
            if e2 == 0:
                out[i] = s * (m1 * 0.5) * (2.0 ** (1 + scale_e8m0 - 127))
            else:
                out[i] = s * (1.0 + m1 / 2.0) * (2.0 ** (e2 + scale_e8m0 - 127))
    return out


def cos_sim(a: np.ndarray, b: np.ndarray) -> float:
    den = float(np.linalg.norm(a) * np.linalg.norm(b))
    return float(np.dot(a, b) / max(1e-12, den))


def sqnr_db(ref: np.ndarray, est: np.ndarray) -> float:
    sig = float(np.sum(ref ** 2))
    err = float(np.sum((ref - est) ** 2))
    return 99.9 if err < 1e-15 else 10.0 * math.log10(max(1e-15, sig) / err)


def main() -> None:
    work = Path(sys.argv[1])
    meta = json.loads((work / "bench_meta.json").read_text(encoding="utf-8"))
    lines = (work / "rtl_out_fwht_kv.txt").read_text(encoding="utf-8").strip().splitlines()
    assert len(lines) == len(meta["records"]), f"line count mismatch {len(lines)} vs {len(meta['records'])}"

    H16 = _h16()
    q_map = {"L0_outlier": np.array(meta["q0"], dtype=np.float64), "L4_normal": np.array(meta["q4"], dtype=np.float64)}
    grouped = {}
    rot_cos_list, inv_cos_list = [], []

    for line, rec in zip(lines, meta["records"]):
        p = line.split()
        idx = int(p[0])
        sc = int(p[1], 16)
        qvec_h = p[2]
        cratio = int(p[3])
        apo = int(p[4])
        knan = int(p[5])
        did_inv = int(p[6])
        assert idx == rec["idx"] and knan == 0
        rot_vec = unpack_bf16_vec(p[7], p[8])
        ref = np.array(rec["ref"], dtype=np.float64)
        if rec["bypass"] == 0:
            rot_cos_list.append(cos_sim(ref @ H16, rot_vec))
            if did_inv:
                inv_vec = unpack_bf16_vec(p[9], p[10])
                inv_cos_list.append(cos_sim(ref, inv_vec))
        est_dom = dequant_rtl(rec["qmode"], rec["mxint8"], apo, sc, qvec_h)
        # Map back via exact orthogonal inverse H16 when rotated so we measure true K reconstruction error!
        est = (est_dom @ H16) if rec["bypass"] == 0 else est_dom
        g = grouped.setdefault((rec["layer"], rec["cfg"]), {"ref": [], "est": [], "apo": [], "cr": []})
        g["ref"].append(ref)
        g["est"].append(est)
        g["apo"].append(apo)
        g["cr"].append(cratio)

    assert min(rot_cos_list) > 0.9999, f"FWHT16 rotation accuracy degraded: {min(rot_cos_list)}"
    if inv_cos_list:
        assert min(inv_cos_list) > 0.9998, f"FWHT16 involution accuracy degraded: {min(inv_cos_list)}"

    report = {
        "model": meta["model"],
        "l0_peak_abs": meta["l0_peak_abs"],
        "fwht16_bf16_rot_min_cosine": round(float(min(rot_cos_list)), 6),
        "fwht16_bf16_involution_min_cosine": round(float(min(inv_cos_list)), 6) if inv_cos_list else None,
        "results": {},
    }
    for (layer, cfg), g in grouped.items():
        R = np.stack(g["ref"])  # (16, 16)
        E = np.stack(g["est"])  # (16, 16)
        q = q_map[layer]
        sc_r = R @ q
        sc_e = E @ q
        prom_rate = float(np.mean(g["apo"]))
        report["results"].setdefault(layer, {})[cfg] = dict(
            kv_cosine=round(cos_sim(R.ravel(), E.ravel()), 6),
            kv_sqnr_db=round(sqnr_db(R.ravel(), E.ravel()), 2),
            attn_score_cosine=round(cos_sim(sc_r, sc_e), 6),
            attn_score_sqnr_db=round(sqnr_db(sc_r, sc_e), 2),
            auto_promoted_pct=round(prom_rate * 100.0, 2),
            avg_payload_comp_x=round(1.0 / (0.25 * (1.0 - prom_rate) + 0.50 * prom_rate) if "nvfp4" in cfg or "autopromote" in cfg else 2.0, 2),
        )

    # Commercial hardware acceptance gates:
    # 1. On L0 extreme +-316 outlier, fwht16_autopromote MUST auto-promote 100% and achieve >0.9999 attn score cosine!
    l0_ap = report["results"]["L0_outlier"]["fwht16_autopromote"]
    assert l0_ap["auto_promoted_pct"] == 100.0 and l0_ap["attn_score_cosine"] > 0.9999, f"L0 autopromote failed: {l0_ap}"
    # 2. On L4 normal Keys, fwht16_autopromote MUST stay 100% in 4x NVFP4 (0% promoted) AND beat raw NVFP4 on Attention Score Cosine & SQNR!
    l4_raw = report["results"]["L4_normal"]["nvfp4_raw"]
    l4_ap = report["results"]["L4_normal"]["fwht16_autopromote"]
    assert l4_ap["auto_promoted_pct"] == 0.0, f"L4 should stay 4x NVFP4: {l4_ap}"
    assert l4_ap["attn_score_cosine"] > l4_raw["attn_score_cosine"], f"FWHT16 should beat raw NVFP4 attn score cos: {l4_ap} vs {l4_raw}"
    assert l4_ap["attn_score_sqnr_db"] > l4_raw["attn_score_sqnr_db"], f"FWHT16 should beat raw NVFP4 attn score SQNR: {l4_ap} vs {l4_raw}"

    (work / "fwht_kv_metrics.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print("=== FWHT16 + AUTO-PROMOTE KV VCS METRICS ===")
    print(json.dumps(report, indent=2), flush=True)


if __name__ == "__main__":
    main()
