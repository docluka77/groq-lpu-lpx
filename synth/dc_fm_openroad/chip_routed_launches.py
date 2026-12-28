"""Account for the winning launch on each nonpositive post-route max endpoint.

Use an explicit DFF QN to inverter to named net relation on the routed
netlist. A launch classification cannot establish the logic traversed or
the slack that would result from modifying the launch.
"""
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from check_chip_groups import read_points
from group_chip_slacks import require
from probe_dot_dma import parse

IMEM = r"\u_imem.gen_predecode.gen_fetch[%d].row_hit [%d]"
CONTROL = "csr_dma_overlap_en"
NAMES = {IMEM % (i, j) for i in range(8) for j in range(8)} | {CONTROL}
INV = re.compile(rb" (?:INV|CKINVDC)x[0-9fp]+_ASAP7_75t_R \w+ \(\.A\((\w+)\),")
FF = re.compile(rb" DFF\w+_ASAP7_75t_R (_\d+_) \(\.CLK\([^()]+\),")
QN = re.compile(rb"    \.QN\((\w+)\),")


def launches(lines):
    drivers, named = {}, {}
    prev2 = prev = b""
    for line in lines:
        if line.startswith(b"    .QN("):
            pin, inst = QN.fullmatch(line.rstrip()), FF.fullmatch(prev2.rstrip())
            if pin and inst:
                require(pin[1] not in drivers, "repeated QN")
                drivers[pin[1]] = inst[1].decode() + "/QN"
        elif line.startswith((b"    .Y(\\u_imem.gen_predecode.gen_fetch[", b"    .Y(csr_dma_overlap_en)")):
            net = line.strip()[3:-3].decode()
            if net in NAMES:
                match = INV.fullmatch(prev.rstrip())
                require(match and net not in named, "ambiguous or non-inverting name")
                named[net] = match[1]
        prev2, prev = prev, line
    require(set(named) == NAMES and set(named.values()) <= drivers.keys(), "unresolved control state")
    mapping = {drivers[pin]: net.lstrip("\\") for net, pin in named.items()}
    require(len(mapping) == 65, "aliased launch")
    return mapping


def classify(points, mapping):
    by_pin = defaultdict(list)
    for dst, (pin, slack) in points.items():
        require(slack <= 0, "positive path in nonpositive table")
        by_pin[pin].append((slack, dst))
    groups = {}
    for label, select in [
        ("dma_overlap", lambda p: mapping.get(p) == CONTROL),
        ("imem_row_hit", lambda p: mapping.get(p, "").startswith("u_imem.")),
        ("other", lambda p: p not in mapping),
    ]:
        pins = {p: rows for p, rows in by_pin.items() if select(p)}
        items = [(slack, dst, p) for p, rows in pins.items() for slack, dst in rows]
        stats = dict(starts=len(pins), endpoints=len(items),
                     sum_ps=round(sum(s for s, _, _ in items), 4))
        if items:
            w, d, p = min(items)
            stats.update(worst_ps=w, start=p, end=d)
            if p in mapping:
                stats["net"] = mapping[p]
        groups[label] = stats
    require(sum(x["endpoints"] for x in groups.values()) == len(points), "incomplete partition")
    return groups


def manifest(path):
    rows = (path / "products.sha256").read_text().splitlines()
    files = {line[66:]: line[:64] for line in rows}
    require(files and len(files) == len(rows), "empty or duplicate product manifest")
    return files


def audit(path):
    files = manifest(path)
    result = {}
    for name in ("metrics.json", "routed_netlist.v", "tt_max_nonpositive.rpt", "ss_max_nonpositive.rpt"):
        h = sha256()
        with (path / name).open("rb") as handle:
            for part in iter(lambda: handle.read(1024 * 1024), b""):
                h.update(part)
        require(h.hexdigest() == files[name], "modified export " + name)
    metrics = json.loads((path / "metrics.json").read_text())
    with (path / "routed_netlist.v").open("rb") as handle:
        mapping = launches(handle)
    result["mapped_launches"] = len(mapping)
    result["routed_sha256"] = files["routed_netlist.v"]
    for corner in ("tt", "ss"):
        name = corner + "_max_nonpositive.rpt"
        with (path / name).open() as handle:
            points = read_points(handle)
        require(len(points) == metrics["nonpositive_path_counts"][corner + "_max"]
                < metrics["per_group_search_limit"], "truncated or inconsistent endpoint table")
        worst = metrics["paths"][corner]["max"]["core"]
        dst = worst["end"] if worst["end"] in points else worst["end"] + "/D"
        require(min(s for _, s in points.values()) == worst["slack_ps"]
                and dst in points and points[dst][1] == worst["slack_ps"]
                and points[dst][0].removesuffix("/QN") == worst["start"].removesuffix("/QN"),
                "core path does not agree")
        result[corner] = dict(report_sha256=files[name], groups=classify(points, mapping))
    return result


def segments(text, corner, label):
    """Split one reported data arrival at an actual pin, keeping propagated launch time."""
    row = parse(text, corner)
    prefix, sep, _ = text.partition("data arrival time")
    require(sep, "missing data arrival")
    lines = [line.split() for line in prefix.strip().splitlines()]
    arrival = float(lines[-1][0])
    pins = [p for p in lines if len(p) >= 6 and p[-3] in ("^", "v")]
    require(len(pins) >= 3 and pins[-1][-2] == row["end"] + "/D" and float(pins[-1][-4]) == arrival,
            "wrong capture pin")
    if label in ("scale", "stream"):
        require(pins[0][-2:] == [row["start"], "(in)"], "wrong DOT source")
        origin = float(pins[0][-4])
        hold = [p for p in pins if re.fullmatch(r"lpx_hold_\d+_src/Y", p[-2])]
        require(hold and pins[2:2*len(hold)+1:2] == hold, "discontinuous input chain")
        for i, out in enumerate(hold):
            cell = out[-2].removesuffix("/Y")
            require(pins[1+2*i][-2] == cell + "/A", "wrong delay buffer pin")
        split = hold[-1]
        row["input_buffer_count"] = len(hold)
    else:
        require(label in ("fifo_w", "fifo_e") and pins[1][-2] == row["start"] + "/QN",
                "wrong FIFO source")
        origin = float(pins[1][-4])
        nets = [i for i, p in enumerate(lines) if p == [f"dma_mem_{label[-1]}_wr_en", "(net)"]]
        require(len(nets) == 1 and nets[0] > 0, "missing or repeated write enable")
        split = lines[nets[0] - 1]
        require(split in pins and split[-2].endswith("/Y"), "wrong grant driver")
    boundary = float(split[-4])
    require(0 < origin < boundary < arrival, "invalid times")
    row.update(origin_ps=origin, split_pin=split[-2], split_ps=boundary, arrival_ps=arrival,
               to_split_ps=round(boundary - origin, 4), after_split_ps=round(arrival - boundary, 4))
    return row


def report(path):
    result = audit(path)
    files = manifest(path)
    name = "directed/paths.json"
    record = (path / name).read_bytes()
    require(sha256(record).hexdigest() == files[name], "modified path receipt")
    reference = json.loads(record)
    for c in ("tt", "ss"):
        paths = {}
        for label in ("scale", "stream", "fifo_w", "fifo_e"):
            name = f"directed/{c}_{label}.rpt"
            raw = (path / name).read_bytes()
            require(sha256(raw).hexdigest() == files[name], "modified path " + name)
            paths[label] = dict(segments(raw.decode(), c, label), sha256=files[name])
            require(all(paths[label][k] == v for k, v in reference[c][label].items()),
                    "directed path and receipt differ")
        result[c]["directed"] = paths
    return result


if __name__ == "__main__":
    print(json.dumps(report(Path(sys.argv[1])), indent=2))
