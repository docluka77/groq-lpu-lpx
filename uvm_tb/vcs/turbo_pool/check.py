#!/usr/bin/env python3
"""Audit turbo_pool (1..64 users) retirement integrity, latency percentiles, and throughput."""
import json
from pathlib import Path
import re
import sys


def percentile(xs, p):
    ys = sorted(xs)
    idx = min(len(ys) - 1, max(0, int((len(ys) * p + 99) // 100) - 1))
    return ys[idx]


def audit_log(sim_log: Path) -> dict:
    text = sim_log.read_text(errors="replace")
    for lvl in ("ERROR", "FATAL"):
        assert re.findall(rf"^UVM_{lvl}\s*:\s*(\d+)\s*$", text, re.M) == ["0"], f"{lvl} in {sim_log}"
    summary_m = re.search(r"\[NEW_UVM_PASS\] (.*)", text)
    assert summary_m, f"Missing NEW_UVM_PASS in {sim_log}"
    totals = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", summary_m.group(1))}

    admits = {}
    live = {}
    order = {}
    latencies = []
    gaps = []
    distinct_masks = set()
    for line in text.splitlines():
        if line.startswith("ADMIT "):
            f = dict(p.split("=") for p in line.split()[1:])
            mask = int(f["mask"], 16)
            t = int(f["cycle"])
            for u in range(64):
                if (mask >> u) & 1:
                    assert u not in admits and u not in live, f"double grant u={u}"
                    admits[u] = t
        elif line.startswith("BATCH "):
            f = dict(p.split("=") for p in line.split()[1:])
            mask = int(f["mask"], 16)
            distinct_masks.add(mask)
            live.update(admits)
            admits.clear()
        elif line.startswith("PREDICT "):
            f = dict(p.split("=") for p in line.split()[1:])
            u, pos, t = int(f["user"]), int(f["pos"]), int(f["cycle"])
            start = live.pop(u)
            latencies.append(t - start + 1)
            prev = order.setdefault(u, [])
            if pos >= 15 and prev:
                gaps.append(t - prev[-1])
            prev.append(t)

    assert not live and not admits, "leaked in-flight users"
    assert len(latencies) == totals["retired"]
    first_t = min(v[0] for v in order.values())
    last_t = max(v[-1] for v in order.values())
    span_all = last_t - 28526 + 1
    out = dict(
        case=sim_log.parent.name,
        totals=totals,
        distinct_masks=len(distinct_masks),
        grant_to_retire=dict(
            count=len(latencies),
            mean=round(sum(latencies) / len(latencies), 2),
            p50=percentile(latencies, 50),
            p99=percentile(latencies, 99),
            worst=max(latencies),
        ),
        tok_per_mcycle_resident=round(totals["retired"] * 1e6 / span_all, 2),
    )
    if gaps:
        # Barrier-aligned decode window if all users have pos>=15
        min_len = min(len(v) for v in order.values())
        out["token_gap"] = dict(
            count=len(gaps),
            mean=round(sum(gaps) / len(gaps), 2),
            p50=percentile(gaps, 50),
            p99=percentile(gaps, 99),
            worst=max(gaps),
        )
        if min_len >= 16 and totals["replacements"] == 0:
            t14 = max(v[14] for v in order.values())
            decode_span = last_t - t14
            fb_tokens = sum(len(v) - 15 for v in order.values())
            out["aligned_decode_cycles"] = decode_span
            out["aligned_tok_per_mcycle"] = round(fb_tokens * 1e6 / decode_span, 2)
    return out


def main() -> None:
    root = Path(sys.argv[1])
    results = [audit_log(p) for p in sorted(root.glob("*/sim.log"))]
    (root / "turbo_audit.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    print("TURBO_POOL_OK", len(results), flush=True)


if __name__ == "__main__":
    main()
