"""Reconcile both setup and hold endpoint tables against the flat one-lane map."""
import argparse
from collections import Counter
from hashlib import sha256
from io import StringIO
import json
from pathlib import Path
import re

import chip_unconstrained as cu
from check_chip_groups import read_points

FIFO = rb"\gen_axis_cdc_bridge.u_axis_bridge.gen_async_cdc.u_cdc_fifo."
CELLS = re.compile(rb"^  (DFF\w+|INV\w+)_ASAP7_75t_R (\w+) \((.*?)\n  \);", re.M | re.S)
READY = {"csr_pready_o": 1, "dma_payload_ready_o": 0, "dma_desc_push_ready_o": 0}


def require(ok, why):
    if not ok:
        raise ValueError(why)


DOT = rb"\gen_lpx_engines.u_lpx_dot.tree_sum_comb "
DOT_ALIAS = b"  assign " + DOT + b"[30:28] = { " + b", ".join([DOT + b"[31]"] * 3) + b" };"


def dot_registers(data, bits):
    """Require all upper sign copies or the exact 29-bit sign alias."""
    alias = data.count(DOT_ALIAS)
    require(alias <= 1, "Duplicate DOT sign aliases")
    expected = [*range(28), 31] if alias else list(range(32))
    require(sorted(bits) == expected, f"Unexpected DOT sum registers {bits}")
    return len(expected)


def registers(data):
    domains, qn, inputs, inv = {}, {}, {}, {}
    bits = []
    for kind, name, body in CELLS.findall(data):
        pins = {k: v.strip() for k, v in cu.PIN.findall(body)}
        if kind.startswith(b"INV"):
            if pins[b"Y"].startswith(FIFO):
                require(set(pins) == {b"A", b"Y"}, "Invalid pointer inverter")
                inv[pins[b"Y"]] = pins[b"A"]
            continue
        ep = name.decode() + "/D"
        require(ep not in domains and pins[b"CLK"] in cu.CLOCK, f"Invalid register {ep}")
        domains[ep] = cu.CLOCK[pins[b"CLK"]]
        qn[pins[b"QN"]] = ep
        d = pins[b"D"]
        if d.startswith(DOT):
            pin = re.fullmatch(rb"\[(\d+)\]", d[len(DOT):])
            require(pin and domains[ep] == "core", f"Invalid DOT input {d!r}")
            bits.append(int(pin[1]))
        if d.startswith(FIFO):
            inputs.setdefault(d, []).append(ep)
    # All non-sum state is invariant across these two reduced configurations.
    width = dot_registers(data, bits)
    require(len(qn) == len(domains) == 87504 + width, "Incorrect DFF census")
    return domains, qn, inputs, inv


def crossings(domains, qn, inputs, inv, timed):
    # Gray = bin ^ (bin >> 1). Only its MSB can directly share the binary flop.
    result = {}
    for direction, launch, capture in ((b"rd", "core", "host_clk"), (b"wr", "host_clk", "core")):
        for bit in range(4):
            base = FIFO + direction
            suffix = b" [%d]" % bit
            ptr = base + (b"_bin_q" if bit == 3 else b"_gray_q") + suffix
            sync = base + b"_gray_sync1_q" + suffix
            source = qn.get(inv.get(ptr))
            first = qn.get(inv.get(sync))
            second, = inputs.get(sync, [])
            require(domains.get(source) == launch and domains.get(first) == capture
                    and domains.get(second) == capture and source in timed and second in timed
                    and first in inputs.get(ptr, []) and first not in timed and first not in result,
                    f"Invalid Gray crossing at {ptr!r}")
            result[first] = dict(pointer=ptr.decode(), bit=bit, launch=launch, capture=capture,
                                 source=source, sync1=sync.decode(), stage2=second)
    require(len({v["source"] for v in result.values()}) == 8, "Aliased Gray pointer bits")
    return result


def partition(domains, groups, tied, cdc):
    seen = set()
    for domain, pins in groups.items():
        bad = {p for p in pins if domains.get(p) != domain}
        require(not bad, f"Unexpected or misclocked {domain} endpoints: {sorted(bad)[:8]}")
        seen.update(pins)
    for label, pins in (("constant", tied), ("CDC", cdc)):
        require(not seen.intersection(pins), f"Overlapping {label} endpoints")
        seen.update(pins)
    require(seen == set(domains), f"Unaccounted endpoints: {sorted(seen ^ domains.keys())[:8]}")


def audit(netlist, path):
    constants = cu.audit(netlist, path)  # binds original asynchronous groups via the exact SDC
    require(constants["reported"] == 40 and not constants["unresolved"], "Unexpected coverage")
    rows = constants["endpoints"]
    tied = {r["endpoint"]: r["value"] for r in rows}
    require({n: v for n, v in tied.items() if not n.endswith("/D")} == READY, "Wrong tied outputs")
    reports = cu.manifest((path / "reports.sha256").read_bytes())
    inputs = (path / "inputs.sha256").read_bytes()
    require(sha256(inputs).hexdigest() == constants["inputs_sha256"], "STA manifest changed")
    require(len(cu.manifest(inputs)) == 14, "Incomplete STA inputs")
    for line in inputs.decode().splitlines()[1:]:
        digest, name = line.split("  ", 1)
        require(sha256((path / name).read_bytes()).hexdigest() == digest, f"Changed STA input {name}")
    data = netlist.read_bytes()
    require(sha256(data).hexdigest() == constants["mapped_sha256"], "Netlist changed")
    domains, qn, ports, inv = registers(data)
    outputs = cu.ports(data, b"output")
    require(len(outputs) == 754 and b"s_axis_tready" in outputs, "Incorrect output census")
    for port in outputs:
        domains[port.decode()] = "host_clk" if port == b"s_axis_tready" else "core"
    groups, hashes = {}, {}
    for corner in ("tt", "ss"):
        for domain in ("core", "host_clk"):
            for delay in ("max", "min"):
                name = f"{corner}_{domain}_{delay}_endpoints.rpt"
                raw = (path / name).read_bytes()
                hashes[name] = sha256(raw).hexdigest()
                require(hashes[name] == reports.get(name), f"Modified endpoint table {name}")
                pins = set(read_points(StringIO(raw.decode())))
                require(groups.setdefault(domain, pins) == pins, f"Inconsistent endpoint set {name}")
    timed = groups["core"] | groups["host_clk"]
    cdc = crossings(domains, qn, ports, inv, timed)
    partition(domains, groups, tied, cdc)
    return dict(mapped_sha256=constants["mapped_sha256"], inputs_sha256=constants["inputs_sha256"],
                sdc_sha256=constants["sdc_sha256"], coverage_sha256=constants["coverage_sha256"],
                report_sha256=hashes, total=len(domains), dff_d=len(qn), outputs=len(outputs),
                dot_sum_registers=len(qn) - 87504,
                timed=len(timed), timed_by_group={g: len(p) for g, p in groups.items()},
                constant_count=len(tied), constant_values=dict(Counter(tied.values())), constants=tied,
                gray_cdc_count=len(cdc), gray_cdc=cdc, unaccounted=0,
                scope="Structural endpoint census only. No slack, CDC integrity or reset signoff.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("netlist", type=Path)
    parser.add_argument("groups", type=Path)
    args = parser.parse_args()
    print(json.dumps(audit(args.netlist, args.groups), indent=2))
