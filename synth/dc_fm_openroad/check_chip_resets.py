"""Check recovery and removal on every buffered synchronized reset domain."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re

from compare_chip_trees import rows, detail, stats, coverage, proof

SOFT = b"\\u_core_rst_sync.async_rst_n "
RESETS = {
    SOFT: ("soft", "core"),
    b"core_rst_n": ("core", "core"),
    b"aon_rst_n": ("aon", "core"),
    b"\\gen_axis_cdc_bridge.u_axis_bridge.gen_async_cdc.u_cdc_fifo.wr_rst_n ": ("axis", "host_clk"),
}


def expected(blob):
    pins = {name: set() for name, _ in RESETS.values()}
    dff = re.compile(rb"^  DFF\w+_ASAP7_75t_R (_\d+_) \((.*?)\n  \);", re.M | re.S)
    for instance, body in dff.findall(blob):
        clk, = re.findall(rb"\.CLK\(([^)]+)\)", body)
        for port, net in re.findall(rb"\.(RESETN|SETN)\(([^)]+)\)", body):
            if net not in RESETS:
                if net != b"1'h1" and not net.endswith(b".async_rst_n "):
                    raise ValueError(f"Unknown async control {net!r}")
                continue
            name, domain = RESETS[net]
            if clk != (b"clk" if domain == "core" else b"s_axis_aclk"):
                raise ValueError(f"Cross-domain reset: {instance!r}")
            pins[name].add((instance + b"/" + port).decode())
    for root, (name, _) in RESETS.items():
        count = sum(blob.count(b"." + pin + b"(" + root + b")") for pin in (b"RESETN", b"SETN"))
        if not count or len(pins[name]) != count:
            raise ValueError(f"Incomplete reset extraction for {name}")
    if len(pins["soft"]) != 2:
        raise ValueError("Expected both software reset synchronizer inputs")
    return pins


def check(folder, mapped, lec):
    raw = mapped.read_bytes()
    before = sha256(raw).hexdigest()
    after = (folder / "inputs.log").read_text().splitlines()[4].split()[0]
    result = {"lec": proof(lec, before, after)}
    fanout = json.loads((lec / "verified.json").read_text())["by_root"]
    coverage(raw, fanout)
    for net in RESETS.keys() - {SOFT}:
        if raw.count(b"(" + net + b")") != 1 + fanout[net.decode()]:
            raise ValueError(f"Missing reset sinks {net}")
    groups = expected(raw)
    union = set.union(*groups.values())
    sources = {}
    for c in ("tt", "ss"):
        for delay, test in (("max", "recovery"), ("min", "removal")):
            stem = folder / f"{c}_{delay}_sync"
            endpoints = rows(stem.with_suffix(".rpt"))
            if endpoints.keys() != union:
                raise ValueError(f"Missing {len(union - endpoints.keys())}, extra {len(endpoints.keys() - union)}")
            text = detail(folder / f"{stem.name}_detail.rpt", endpoints, c, delay, "asynchronous")
            if f"({test} check against rising-edge clock " not in text:
                raise ValueError(f"Incorrect {test} detail")
            data = {}
            for name, pins in groups.items():
                pts = {p: endpoints[p] for p in pins}
                source, = {s for s, _ in pts.values()}
                if not source.endswith("/QN") or sources.setdefault(name, source) != source:
                    raise ValueError(f"Wrong reset launch for {name}")
                data[name] = dict(launch=source, **stats(pts))
            result[f"{c}_{test}"] = data
    if len(set(sources.values())) != len(RESETS):
        raise ValueError("Reset launch registers are not distinct")
    return result


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("folder", type=Path)
    ap.add_argument("mapped", type=Path, help="Original chip map before buffer insertion")
    ap.add_argument("lec", type=Path, help="Tree-cut proof directory")
    print(json.dumps(check(**vars(ap.parse_args())), indent=2))
