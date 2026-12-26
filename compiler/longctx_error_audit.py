#!/usr/bin/env python3
"""Audit the 32K Split-KV fixture against pass 0 and the observed-state replay.

Run with PASS0_LOG OBSERVED_LOG RECEIPT and optionally --wide-product.
JSON goes to stdout. The selected schedule is checked against RTL.
The other configurations are software diagnostics for this fixed fixture.
"""

from __future__ import annotations

import argparse
from enum import IntEnum
from hashlib import sha256
import json
from pathlib import Path
import re
import sys
from typing import NamedTuple

import numpy as np


SEED = 20261220
STAGES = ("tiles", "tree1", "tree2", "tree3", "relay")


class Level(IntEnum):
    """Cumulative ablations, each adding one approximation."""
    FP64 = 0
    QK_RNE_INT8 = 1
    TILE_LUT = 2
    ALPHA_LUT = 3
    ALPHA_QUARTERS = 4
    PV_RNE = 5
    PV_INT8 = 6
    SCALE_RNE = 7
    WIDE_PRODUCT = 8  # enable saturated state addition, keep product wide
    AS_BUILT = 9      # clip the product to int8 before dividing by four


class State(NamedTuple):
    peak: np.ndarray       # one scalar maximum per chip
    numerator: np.ndarray  # 16 lanes per chip
    mass: np.ndarray       # diagnostic scalar, never supplied to the RTL

    def rows(self, start):
        return State(*(a[start::2] for a in self))


def fixture():
    # Preserve the preceding 8K and 16K draws in llm_ultralong_32k/prepare.py.
    rng = np.random.default_rng(SEED)
    for n in (8192, 16384, 32768):
        q = rng.integers(-8, 9, 16, dtype=np.int8)
        k = rng.integers(-8, 9, (n, 16), dtype=np.int8)
        v = rng.integers(-6, 7, (n, 16), dtype=np.int8)
    k[4000] = q
    v[4000] = [12, -10, 14, -8, 11, -9, 13, -7, 10, -12, 9, -11, 15, -6, 8, -14]
    k[28000] = 2 * q
    v[28000] = [24, 18, -22, 16, -20, 26, -14, 19, -25, 17, 21, -18, 23, -15, 20, -24]
    return q, k, v


def fp64_reference(dots, values):
    """Original fixture scale: integer dot / 16, then exp of delta / 16."""
    weights = np.exp((dots.astype(np.float64) - dots.max()) / 256.0)
    return (weights / weights.sum()) @ values.astype(np.float64)


def rne(x, divisor):
    """Round signed integer ratios to nearest even, including negative ties."""
    q, r = np.divmod(x, divisor)
    return q + ((2 * r > divisor) | ((2 * r == divisor) & ((q & 1) == 1)))


# Indexed by distance below the running maximum. Keep the discontinuity at 64.
_EXP = np.array([base - slope * i
                 for base, slope in ((127, 4), (95, 3), (71, 2), (55, 2),
                                     (39, 1), (31, 1), (23, 1), (15, 1))
                 for i in range(8)] + [1], dtype=np.int64)


def lut(delta):
    return _EXP[np.clip(-delta, 0, 64)]


def clip8(x, counters, op):
    stats = counters.setdefault(op, {"elements": 0, "below": 0, "above": 0})
    stats["elements"] += int(np.size(x))
    stats["below"] += int(np.count_nonzero(x < -128))
    stats["above"] += int(np.count_nonzero(x > 127))
    return np.clip(x, -128, 127)


def rescale(state, peak, level, counters, widen):
    delta = state.peak - peak
    if level < Level.ALPHA_LUT:
        factor = np.exp(delta / 16.0)
    else:
        code = lut(clip8(delta, counters, "max_sub"))
        if level == Level.ALPHA_LUT:
            factor = code / 128.0
        else:
            alpha = rne(code, 32)
            hist = counters.setdefault("alpha_codes_per_vector", [0] * 5)
            for i, n in enumerate(np.bincount(alpha, minlength=5)):
                hist[i] += int(n)
            factor = alpha / 4.0
            if level >= Level.SCALE_RNE:
                product = state.numerator * alpha[:, None]
                if level == Level.AS_BUILT and not widen:
                    keep = (delta == 0)[:, None]
                    clipped = (product < -128) | (product > 127)
                    counters["vmul_clips_at_unchanged_max"] = (
                        counters.get("vmul_clips_at_unchanged_max", 0)
                        + int(np.count_nonzero(keep & clipped)))
                    product = clip8(product, counters, "vmul_before_shift")
                return rne(product, 4), state.mass * factor
    return state.numerator * factor[:, None], state.mass * factor


def combine(peak, left, right, level, counters):
    summed = left[0] + right[0]
    if level >= Level.WIDE_PRODUCT:
        summed = clip8(summed, counters, "vadd")
    return State(peak, summed, left[1] + right[1])


def merge(a, b, level, counters, widen):
    peak = np.maximum(a.peak, b.peak)
    left = rescale(a, peak, level, counters, widen)
    right = rescale(b, peak, level, counters, widen)
    return combine(peak, left, right, level, counters)


def one_pass(dots, values, level, stats, wide_stages):
    # All eight chips execute the same 16-row tile number in parallel.
    counters = stats.setdefault("tiles", {})
    if level == Level.FP64:
        scores = dots / 16.0
    else:
        scores = clip8(rne(dots, 16), counters, "qk")
    scores = scores.reshape(8, -1, 16)
    values = values.reshape(8, -1, 16, 16)
    state = None
    for tile in range(scores.shape[1]):
        s = scores[:, tile]
        peak = s.max(axis=1)
        if state is not None:
            peak = np.maximum(peak, state.peak)
        delta = s - peak[:, None]
        if level < Level.TILE_LUT:
            weights = np.exp(delta / 16.0)
            pv = np.einsum("ij,ijk->ik", weights, values[:, tile].astype(np.float64))
            mass = weights.sum(axis=1)
        else:
            weights = lut(clip8(delta, counters, "score_sub"))
            dot = np.einsum("ij,ijk->ik", weights, values[:, tile])
            pv = rne(dot, 128) if level >= Level.PV_RNE else dot / 128.0
            if level >= Level.PV_INT8:
                pv = clip8(pv, counters, "pv")
            mass = weights.sum(axis=1) / 128.0
        if state is None:
            state = State(peak, pv, mass)
        else:
            # The new tile already used the common peak. Only history is scaled.
            history = rescale(state, peak, level, counters, "tiles" in wide_stages)
            state = combine(peak, history, (pv, mass), level, counters)
    # Pair 0/1, 2/3, 4/5, 6/7, then 0/2 and 4/6, then 0/4.
    for stage in ("tree1", "tree2", "tree3"):
        state = merge(state.rows(0), state.rows(1), level, stats.setdefault(stage, {}),
                      stage in wide_stages)
    return state


def predict(dots, values, level, wide_stages=()):
    """Every ablation carries its own first-pass state into the same final merge."""
    stats = {"pass0": {}, "pass1": {}, "relay": {}}
    halves = [one_pass(d, v, level, stats[f"pass{i}"], wide_stages)
              for i, (d, v) in enumerate(zip(np.split(dots, 2), np.split(values, 2)))]
    final = merge(halves[1], halves[0], level, stats["relay"], "relay" in wide_stages)
    return halves[0], final, stats


def poisoned_output(wide_product):
    """Recompute the merged output when all 16 carried lanes are +127."""
    q, k, v = fixture()
    level = Level.WIDE_PRODUCT if wide_product else Level.AS_BUILT
    dots = k.astype(np.int64) @ q.astype(np.int64)
    halves = [one_pass(d, x, level, {}, ()) for d, x in
              zip(np.split(dots, 2), np.split(v.astype(np.int64), 2))]
    carry = halves[0]._replace(numerator=np.full((1, 16), 127, dtype=np.int64))
    result = merge(halves[1], carry, level, {}, False)
    return result.numerator[0, ::-1].astype(np.int8).tobytes().hex()


def parse_log(raw, seed):
    text = raw.decode("utf-8")
    if f"+ntb_random_seed={seed}" not in text.split("\n", 1)[0].split():
        raise ValueError(f"wrong simulation seed, expected {seed}")
    for status in ("ERROR", "FATAL"):
        if re.findall(rf"^UVM_{status}\s*:\s*(\d+)\s*$", text, re.M) != ["0"]:
            raise ValueError(f"missing or nonzero UVM_{status} summary")
    marker = re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\].* cycles=(\d+) readbacks=2 crc_recovered=0\s*$",
                        text, re.M)
    if len(marker) != 1:
        raise ValueError("missing or duplicate successful two-readback summary")
    records = []
    for line in text.splitlines():
        if line.startswith("READBACK"):
            match = re.fullmatch(r"READBACK cyc=(\d+) chip=(\d+) data=([0-9a-fA-F]{32})", line)
            if not match:
                raise ValueError(f"bad readback: {line}")
            cycle, chip, data = match.groups()
            records.append([int(cycle), int(chip), data.lower()])
    if ([row[1] for row in records] != [1, 2] or
            not records[0][0] < records[1][0] < int(marker[0])):
        raise ValueError("expected one maximum followed by one output")
    return records


def verify_receipt(pass0, observed, receipt):
    logs = [pass0, observed]
    hashes = [sha256(raw).hexdigest() for raw in logs]
    inputs = [digest for name, digest in receipt["inputs"].items()
              if name.endswith("03_prog_test_9953/sim.log")]
    if inputs != [hashes[0]] or receipt["replays"]["observed"]["sim_log_sha256"] != hashes[1]:
        raise ValueError("pass 0 or observed relay log hash mismatch")
    records = [parse_log(raw, seed) for raw, seed in zip(logs, (9953, 9954))]
    for i, rows in enumerate(records):
        if rows != receipt[f"pass{i}_readbacks"]:
            raise ValueError(f"pass {i} readbacks differ from handoff receipt")
    return hashes, records


def verify_words(state, records, name):
    peak, output = [np.frombuffer(bytes.fromhex(row[2])[::-1], dtype=np.int8).astype(np.int64)
                    for row in records]
    if not np.all(peak == state.peak[0]):
        raise ValueError(f"{name} maximum mismatch: RTL {peak.tolist()} vs model {state.peak[0]}")
    if not np.array_equal(output, state.numerator[0]):
        raise ValueError(f"{name} output mismatch: RTL {output.tolist()} vs model {state.numerator[0]}")
    return output


def cosine(a, b):
    denom = np.linalg.norm(a) * np.linalg.norm(b)
    return float(np.dot(a, b) / denom) if denom else None


def metrics(state, ref):
    out = state.numerator[0]
    # The transport carries (maximum, numerator) only. The mass is an
    # auxiliary sum of weights before any channel-specific saturation.
    mass = float(state.mass[0])
    residual = out / mass - ref
    return dict(peak=state.peak[0].item(), numerator=out.tolist(),
                cosine=cosine(out, ref), numerator_norm_ratio=float(np.linalg.norm(out) / np.linalg.norm(ref)),
                diagnostic_mass=mass, normalized_residual=residual.tolist(),
                normalized_relative_l2=float(np.linalg.norm(residual) / np.linalg.norm(ref)))


def audit(pass0, observed, receipt, wide_product=False):
    observed_mode = "wide_product" if wide_product else "as_built"
    hashes, records = verify_receipt(pass0, observed, receipt)
    q, k, v = fixture()
    dots = k.astype(np.int64) @ q.astype(np.int64)
    values = v.astype(np.int64)
    ref = fp64_reference(dots, values)
    ref0 = fp64_reference(dots[:16384], values[:16384])
    results = {}
    measurements = {}
    saturation = {}
    scenarios = [(level.name.lower(), level, ()) for level in Level]
    for stage in STAGES:
        scenarios.append((f"wide_only_{stage}", Level.AS_BUILT, (stage,)))
    for name, level, wide in scenarios:
        first, final, stats = predict(dots, values, level, wide)
        if level == Level.FP64:
            for state, expected in ((first, ref0), (final, ref)):
                np.testing.assert_allclose(state.numerator[0] / state.mass[0], expected,
                                           rtol=1e-11, atol=1e-12)
        if name in ("as_built", "wide_product"):
            saturation[name] = stats
        if name == observed_mode:
            for tag, state, rows, truth in (("pass0", first, records[0], ref0),
                                             ("relay", final, records[1], ref)):
                actual = verify_words(state, rows, tag)
                measurements[tag] = dict(readbacks=rows, output=actual.tolist(),
                                         cosine=cosine(actual, truth), exact_words=2)
        results[name] = dict(pass0=metrics(first, ref0), merged=metrics(final, ref))
    return dict(
        fixture=dict(seed=SEED, tokens=32768, chips=8, tile_rows=16,
                     tensor_sha256=sha256(q.tobytes() + k.tobytes() + v.tobytes()).hexdigest(),
                     fp64_output=ref.tolist(), fp64_pass0=ref0.tolist()),
        actual_rtl=measurements, observed_mode=observed_mode,
        log_sha256=dict(pass0=hashes[0], observed_relay=hashes[1]),
        cumulative_order=[level.name.lower() for level in Level],
        software_diagnostics=results,
        stage_counters=saturation,
        wide_product_cosine_delta=(results["wide_product"]["merged"]["cosine"]
                                   - results["as_built"]["merged"]["cosine"]),
        interpretation=[
            f"Only {observed_mode} is checked against these two UVM logs. Other modes are software diagnostics.",
            "Each wide_only case removes pre-shift saturation at one level in both passes.",
            "Alpha codes 0..4 represent quarter steps. Counts are per rescaled 16-lane vector.",
            "Max subtraction counts scalars. Other saturation counters count individual lanes.",
            "Cosine uses the raw numerator. Normalized residuals use a diagnostic mass absent in RTL.",
            "The fixture is generated integer data. Stage deltas depend on ablation order.",
        ],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pass0_log", type=Path)
    parser.add_argument("observed_log", type=Path)
    parser.add_argument("receipt", type=Path)
    parser.add_argument("--wide-product", action="store_true", help="expect the wide-product schedule")
    args = parser.parse_args()
    report = audit(args.pass0_log.read_bytes(), args.observed_log.read_bytes(),
                   json.loads(args.receipt.read_text(encoding="utf-8")), args.wide_product)
    print(json.dumps(report, indent=2, allow_nan=False))
    print("LONGCTX_ERROR_AUDIT_PASS passes=2 words=4 "
          f"rtl_cosine={report['actual_rtl']['relay']['cosine']:.6f} "
          f"wide_cosine={report['software_diagnostics']['wide_product']['merged']['cosine']:.6f}",
          file=sys.stderr)


if __name__ == "__main__":
    main()
