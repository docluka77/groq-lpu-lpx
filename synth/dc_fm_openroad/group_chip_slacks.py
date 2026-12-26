"""Attribute one flat ASAP7 map's core setup slack to launch and capture signals.

Run once per map. Compare semantic buckets, never Yosys cell IDs across maps.
This is a diagnostic on existing reports, not a proof of path sensitization,
cell ownership, physical timing, or the causal effect of an RTL modification.
"""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
from io import StringIO
import json
from pathlib import Path
import re

if __package__:
    from .check_chip_groups import read_points
else:
    from check_chip_groups import read_points

PINS = re.compile(rb"\.(\w+)\(([^)]+)\)")
GENERATED = re.compile(rb"_\d+_(?:\[.*\])?$")
INDEX = re.compile(r" *\[[0-9:]+\]")
SCALE = 10000  # report resolution, 0.0001 ps


def require(ok, why):
    if not ok:
        raise ValueError(why)


def named(net):
    return net and not GENERATED.fullmatch(net) and not net.startswith((b"lpx_eco_", b"1'"))


def registers(path, expected):
    """One streaming pass. Retain just flop pins, inverter outputs and buffers."""
    digest = sha256()
    flops, inv, buf = {}, {}, {}
    body = None
    with path.open("rb", buffering=1 << 20) as stream:
        for line in stream:
            digest.update(line)
            if body is None:
                if line.startswith((b"  DFF", b"  INV", b"  BUF")):
                    kind, inst = line[2:5], line.split()[1]
                    body = b""
                continue
            if not line.startswith(b"  );"):
                body += line
                require(len(body) < 8192, "Unrecognized flat cell syntax")
                continue
            pins = {p: n.strip() for p, n in PINS.findall(body)}
            body = None
            if kind == b"DFF":
                require(inst not in flops, "Duplicate flop")
                flops[inst] = pins[b"QN"], pins[b"D"]
            elif kind == b"INV" and named(pins[b"Y"]):
                a, y = pins[b"A"], pins[b"Y"]
                # Do not choose between conflicting named consumers.
                inv[a] = y if inv.get(a, y) == y else None
            elif kind == b"BUF":
                buf[pins[b"Y"]] = pins[b"A"]
    require(body is None and flops and digest.hexdigest() == expected, "Wrong or incomplete mapped netlist")

    def label(qn, data):
        if named(qn):
            return "QN:" + qn.decode().lstrip("\\")
        if inv.get(qn):
            return "INV:" + inv[qn].decode().lstrip("\\")
        seen = set()
        while data in buf:
            require(data not in seen, "Buffer cycle")
            seen.add(data)
            data = buf[data]
        if named(data):
            return "D:" + data.decode().lstrip("\\")
        return "unknown"

    return {name.decode(): label(*pins) for name, pins in flops.items()}


def resolve(pin, names, suffix):
    cell, sep, port = pin.partition("/")
    if not sep:
        return "port:" + pin
    require(port == suffix and cell in names, "Unexpected path pin " + pin)
    return names[cell]


def family(name):
    # These are signal families. A D input, or a Q net named for a consumer,
    # need not identify the RTL instance which owns the capture register.
    if name == "unknown":
        return name
    net = name.split(":", 1)[1]
    if "u_lpx_dot." in net or net.startswith(("dot_", "gen_lpx_engines.dot_")):
        return "DOT"
    if "fwht" in net:
        return "FWHT"
    if "u_imem." in net:
        return "IMEM"
    if "bank_rdata" in net:
        return "MEM_bank_rdata"
    if "u_mem_" in net:
        return "MEM_other"
    if "u_pe_mul.p" in net:
        return "MXM_product"
    if "mxm_" in net:
        return "MXM_other"
    if "u_vxm." in net:
        return "VXM"
    if "kv_quant" in net:
        return "KV_quant"
    return "other_named"


class Stats:
    def __init__(self):
        self.n = self.bad = self.tns = 0
        self.worst = None
        self.top = {100: [0, 0], 1000: [0, 0]}

    def add(self, rank, slack):
        self.n += 1
        self.bad += int(slack < 0)
        self.tns += min(slack, 0)
        if self.worst is None or slack < self.worst:
            self.worst = slack
        for limit, values in self.top.items():
            if rank < limit:
                values[0] += 1
                values[1] += min(slack, 0)

    def result(self):
        out = dict(endpoints=self.n, violating=self.bad, negative_sum_ps=self.tns / SCALE,
                   worst_ps=self.worst / SCALE if self.n else None)
        for limit, (n, tns) in self.top.items():
            out[f"top{limit}"] = dict(count=n, negative_sum_ps=tns / SCALE)
        return out


def read_table(root, corner, ref):
    name = f"{corner}_core_max_endpoints.rpt"
    data = (root / name).read_bytes()
    digest = sha256(data).hexdigest()
    manifest = (root / "reports.sha256").read_text().splitlines()
    require([s for s in manifest if s.endswith("  " + name)] == [digest + "  " + name],
            "Wrong report digest " + name)
    points = read_points(StringIO(data.decode()))
    rows = sorted((round(s * SCALE), end, start) for end, (start, s) in points.items())
    expected = ref[corner]["core_max"]
    require(len(rows) == expected["endpoints"] and
            sum(s < 0 for s, _, _ in rows) == expected["violating"] and
            sum(min(0, s) for s, _, _ in rows) == round(expected["negative_sum_ps"] * SCALE) and
            abs(rows[0][0] / SCALE - expected["worst_ps"]) <= .02, "groups.json disagreement " + name)
    return rows, digest


def clusters(ends):
    """Report geometric-looking numeric runs as a hypothesis only."""
    if not all(re.fullmatch(r"_\d+_/D", e) for e in ends):
        return []
    groups = []
    for n in sorted(int(e[1:-3]) for e in ends):
        if not groups or n - groups[-1]["last_id"] > 2000:
            groups.append(dict(first_id=n, last_id=n, count=0))
        groups[-1]["last_id"] = n
        groups[-1]["count"] += 1
    return groups


def summarize(rows, names, source, cohort):
    buckets = {k: defaultdict(Stats) for k in ("launch_family", "capture_family", "pair",
               "launch_signal", "capture_signal", "cohort_capture", "cohort_launch")}
    totals = {k: Stats() for k in ("all", "tt_dominant_launch", "tt_cohort", "tt_cohort_same_source")}
    for rank, (slack, end, start) in enumerate(rows):
        launch = INDEX.sub("", resolve(start, names, "QN"))
        capture = INDEX.sub("", resolve(end, names, "D"))
        lf, cf = family(launch), family(capture)
        totals["all"].add(rank, slack)
        for key, value in (("launch_family", lf), ("capture_family", cf), ("pair", lf + " -> " + cf),
                           ("launch_signal", launch), ("capture_signal", capture)):
            buckets[key][value].add(rank, slack)
        if source and start == source:
            totals["tt_dominant_launch"].add(rank, slack)
        if end in cohort:
            totals["tt_cohort"].add(rank, slack)
            buckets["cohort_capture"][capture].add(rank, slack)
            buckets["cohort_launch"][launch].add(rank, slack)
            if start == source:
                totals["tt_cohort_same_source"].add(rank, slack)
    out = {k: s.result() for k, s in totals.items()}
    out["cutoffs"] = {}
    for n in (100, 1000):
        if len(rows) >= n:
            limit = rows[n-1][0]
            out["cutoffs"][n] = dict(slack_ps=limit / SCALE,
                                     tied=sum(s == limit for s, _, _ in rows),
                                     taken=sum(s == limit for s, _, _ in rows[:n]))
    out["worst"] = dict(start=rows[0][2], end=rows[0][1],
                        launch=resolve(rows[0][2], names, "QN"), capture=resolve(rows[0][1], names, "D"))
    for field, table in buckets.items():
        require(sum(v.n for v in table.values()) == (len(cohort) if field.startswith("cohort") else len(rows)),
                "Incomplete attribution " + field)
        out[field] = {k: v.result() for k, v in sorted(table.items(), key=lambda p: (p[1].tns, p[0]))}
    return out


def audit(netlist, root):
    ref = json.loads((root / "groups.json").read_text())
    expected = ref["mapped_sha256"]
    inputs = (root / "inputs.sha256").read_text().splitlines()
    sdc = sha256((root / "map.sdc").read_bytes()).hexdigest()
    require(inputs[0].split()[0] == expected and sdc == ref["inputs"]["map.sdc"]
            and inputs.count(sdc + "  map.sdc") == 1, "Mismatched STA inputs")
    names = registers(netlist, expected)
    out = dict(mapped_sha256=expected, sdc_sha256=sdc, flops=len(names),
               scope="Core setup only. One worst path per endpoint. Top N sorted by slack, endpoint, start.",
               labels="QN or direct INV output, else D after buffers. Named nets are proxies, not ownership. "
                      "No cell IDs matched across maps. Unresolved cells remain unknown.",
               cohort_rule="TT violating endpoints of the most frequent single launch pin. "
                           "SS uses identical endpoint IDs within this map. ID gaps >2000 form descriptive "
                           "clusters only, not proof of SRAM identity.")
    for corner in ("tt", "ss"):
        rows, digest = read_table(root, corner, ref)
        if corner == "tt":
            endpoints = {e for _, e, _ in rows}
            counts = Counter(s for v, _, s in rows if v < 0)
            source = min(counts, key=lambda s: (-counts[s], s)) if counts else None
            cohort = {e for v, e, s in rows if v < 0 and s == source}
            out["tt_source"] = dict(pin=source, signal=resolve(source, names, "QN") if source else None,
                                    clusters=clusters(cohort))
        else:
            require(endpoints == {e for _, e, _ in rows}, "Core TT and SS endpoint sets differ")
        out[corner] = summarize(rows, names, source, cohort)
        out[corner]["report_sha256"] = digest
        del rows
    return out


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("netlist", type=Path)
    parser.add_argument("groups", type=Path)
    args = parser.parse_args()
    print(json.dumps(audit(args.netlist, args.groups), indent=2))
