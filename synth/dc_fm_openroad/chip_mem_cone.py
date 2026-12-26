"""Audit ICU reachability of the 24 single-superlane MEM bank address bits.

The netlist must be a flat Yosys ASAP7 gate export with 4 banks per side
and 3 address bits. DFFs terminate combinational cones. A connected cone
does not imply a sensitizable path. Optional TT/SS reports identify only
the particular directed ICU paths reported by the map STA flow.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re

if __package__:
    from .chip_nim_cone import CELL, PIN, PREFIX, ROOT
else:
    from chip_nim_cone import CELL, PIN, PREFIX, ROOT


BANK = re.compile(rb"^  wire \[2:0\] (\\gen_superlane\[\d+\]\.u_lpu_core\.u_mem_[we]"
                  rb"\.gen_banks\[\d+\]\.bank_addr) +;", re.M)
BUSES = {PREFIX + b"u_lpu_core.u_mem_%s.gen_banks[%d].bank_addr" % (side, index):
         (side.decode(), index) for side in (b"w", b"e") for index in range(4)}
TARGETS = {bus + b" [%d]" % bit: f"{side}{index}[{bit}]"
           for bus, (side, index) in BUSES.items() for bit in range(3)}
VECTOR = re.compile(rb"^  (?:input|output|wire) \[(\d+):(\d+)\] (\S+?) *;", re.M)
ASSIGN = re.compile(rb"^  assign (.+?) = (.+);$", re.M)
REF = re.compile(rb"(\\\S+|[\w$]+) *(?:\[(\d+)(?::(\d+))?\])?")
NUM = r"-?\d+(?:\.\d+)?"
POINT = re.compile(rf"^\s*{NUM}\s+({NUM})\s+[\^v] (\w+)/(\w+) \((\w+)_ASAP7_75t_R\)\s*$", re.M)


def bits(expr, widths):
    """Expand plain Yosys wire aliases in MSB-first concatenation order."""
    expr = expr.strip()
    if expr.startswith(b"{") and expr.endswith(b"}"):
        return [bit for term in expr[1:-1].split(b",") for bit in bits(term, widths)]
    const = re.fullmatch(rb"(\d+)'([bh])([0-9a-fxz]+)", expr)
    if const:
        size, radix, digits = const.groups()
        if b"x" in digits or b"z" in digits:
            return [b"1'hx"] * int(size)
        value = int(digits, 16 if radix == b"h" else 2)
        return [b"1'h1" if value & (1 << i) else b"1'h0" for i in reversed(range(int(size)))]
    ref = REF.fullmatch(expr)
    if not ref:
        raise ValueError(f"Unsupported wire alias: {expr[:120]!r}")
    name, first, last = ref.groups()
    if first is None:
        if name not in widths:
            return [name]
        a, b = widths[name]
    else:
        a, b = int(first), int(last or first)
    step = 1 if a <= b else -1
    sep = b" " if name.startswith(b"\\") else b""
    return [name + sep + b"[%d]" % i for i in range(a, b + step, step)]


def aliases(data):
    widths = {name: (int(a), int(b)) for a, b, name in VECTOR.findall(data)}
    links = {}
    for match in ASSIGN.finditer(data):
        lhs, rhs = match.groups()
        outs = bits(lhs, widths)
        try:
            ins = bits(rhs, widths)
        except ValueError:
            ins = []
        # Unsupported RHS expressions outside the audited cones are irrelevant.
        # Inside a cone they must fail, never masquerade as a disconnected bit.
        if len(outs) != len(ins):
            ins = [None] * len(outs)
        for dest, src in zip(outs, ins):
            if dest in links:
                raise ValueError(f"Multiple assignments for {dest!r}")
            links[dest] = src
    return links


def resolve(net, links):
    if net not in links:
        return net
    seen = set()
    while net in links:
        if net in seen or links[net] is None:
            raise ValueError(f"Cyclic or unsupported alias at {net!r}")
        seen.add(net)
        net = links[net]
    return net


def cone(net, root, upstream, links, primary, cache):
    """Visit *all* fan-ins, even when one has already reached the root."""
    stack = [(net, False)]
    active = set()
    while stack:
        here, done = stack.pop()
        if here in cache:
            continue
        if here in primary or here in (b"1'h0", b"1'h1"):
            cache[here] = False
            continue
        if here not in upstream:
            raise ValueError(f"Missing driver for {here!r}")
        deps = [resolve(n, links) for n in upstream[here]]
        if done:
            active.remove(here)
            cache[here] = here == root or any(cache[n] for n in deps)
        else:
            if here in active:
                raise ValueError(f"Combinational cycle at {here!r}")
            active.add(here)
            stack.append((here, True))
            stack.extend((n, False) for n in deps)
    return cache[net]


def read_path(sta, corner):
    text = (sta / f"{corner}_icu.rpt").read_text()
    for field, expected in (("Path Group", "core"), ("Path Type", "max"), ("Corner", corner)):
        if re.findall(rf"^{field}: (.+)$", text, re.M) != [expected]:
            raise ValueError(f"Invalid {corner} ICU {field}")
    start, = re.findall(r"^Startpoint: (\w+)\b", text, re.M)
    end, = re.findall(r"^Endpoint: (\w+)\b", text, re.M)
    arrivals = list(re.finditer(rf"^\s*({NUM})\s+data arrival time\s*$", text, re.M))
    if len(arrivals) != 2:
        raise ValueError(f"Expected two {corner} arrival records")
    arrival, neg = (float(m[1]) for m in arrivals)
    required = [float(x) for x in re.findall(rf"^\s*({NUM})\s+data required time\s*$", text, re.M)]
    (slack, status), = re.findall(rf"^\s*({NUM})\s+slack \((MET|VIOLATED)\)\s*$", text, re.M)
    slack = float(slack)
    if (arrival != -neg or len(required) != 2 or required[0] != required[1]
            or abs(required[0] - arrival - slack) > 0.0002
            or (slack != 0 and (slack < 0) != (status == "VIOLATED"))):
        raise ValueError(f"Inconsistent {corner} timing arithmetic")
    section = text[:arrivals[0].start()]
    points = [(float(t), inst.encode(), pin.encode(), kind.encode())
              for t, inst, pin, kind in POINT.findall(section)]
    if (len(points) != len(re.findall(r"\s[\^v]\s", section)) or len(points) < 4
            or points[0][1:3] != (start.encode(), b"CLK")
            or points[1][1:3] != (start.encode(), b"QN")
            or points[-1][1:3] != (end.encode(), b"D") or points[-1][0] != arrival
            or any(pin != b"Y" for _, _, pin, _ in points[2:-1])):
        raise ValueError(f"Incomplete or invalid {corner} data path")
    return dict(start=start, end=end, arrival_ps=arrival, slack_ps=slack), points


def inspect_path(info, points, cells, links, root, labels):
    previous = None
    hits = []
    for t, inst, pin, expected in points:
        if inst not in cells:
            raise ValueError(f"Missing STA instance {inst!r}")
        kind, pins = cells[inst]
        if kind != expected or pin not in pins:
            raise ValueError(f"STA cell or pin mismatch at {inst!r}")
        if pin == b"CLK":
            continue
        if pin == b"Y":
            if previous not in {resolve(n, links) for p, n in pins.items() if p != b"Y"}:
                raise ValueError(f"Broken STA path at {inst!r}")
        elif not kind.startswith(b"DFF"):
            raise ValueError(f"Expected a DFF at {inst!r}")
        net = resolve(pins[pin], links)
        if pin == b"D":
            if net != previous:
                raise ValueError("Broken STA endpoint connection")
            continue
        if net == root:
            if "icu_arrival_ps" in info:
                raise ValueError("Repeated ICU driver on STA path")
            info["icu_arrival_ps"] = t
        if net in labels:
            hits.append(dict(cell=inst.decode(), arrival_ps=t, bits=labels[net]))
        previous = net
    if "icu_arrival_ps" not in info:
        raise ValueError("Reported path does not pass through the ICU driver")
    return dict(info, bank_addr=hits)


def outside_host(resolved, root, upstream, links, primary):
    """Classify connectivity excluding paths crossing the two host write ports.

    This graph query changes neither the netlist nor the timing constraints.
    It separates the VLIW address selector from KV and DMA arbitration.
    """
    port_bits = [PREFIX + b"sram_" + side + b"_wr_" + name + b" " + bit
                 for side in (b"w", b"e")
                 for name, width in ((b"en", 1), (b"bank", 2), (b"addr", 3))
                 for bit in ([b""] if width == 1 else [b"[%d]" % i for i in range(width)])]
    boundary = {resolve(net.strip(), links): False for net in port_bits}
    if (len(boundary) != 12 or not boundary.keys() <= upstream.keys()
            or root in boundary or set(resolved.values()) & boundary.keys()):
        raise ValueError("Expected twelve independent host write pins")
    return sorted(label for label, net in resolved.items()
                  if cone(net, root, upstream, links, primary, boundary))


def trace(netlist, sta=None, host_boundary=False):
    data = netlist.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    reports = {}
    if sta is not None:
        rows = (sta / "inputs.log").read_text().splitlines()
        # run_chip_map_sta.sh writes four provenance lines then sha256sum.
        if len(rows) < 5 or not re.fullmatch(rf"{digest}\s+\S.*", rows[4]):
            raise ValueError("Timing reports refer to another netlist or lack a netlist digest")
        reports = {corner: read_path(sta, corner) for corner in ("ss", "tt")}
    wanted = {inst for _, points in reports.values() for _, inst, _, _ in points}
    buses = BANK.findall(data)
    if len(buses) != 8 or set(buses) != set(BUSES):
        raise ValueError("Expected eight single-superlane [2:0] bank_addr wires")
    if not re.search(rb"^  wire effective_icu_en;", data, re.M):
        raise ValueError("Missing effective_icu_en wire")
    links = aliases(data)
    primary = set()
    for hi, name in re.findall(rb"^  input (?:\[(\d+):0\] )?(\w+);", data, re.M):
        if hi:
            primary.update(name + b"[%d]" % i for i in range(int(hi) + 1))
        else:
            primary.add(name)
    root = resolve(ROOT, links)
    resolved = {label: resolve(raw, links) for raw, label in TARGETS.items()}
    labels = {}
    for label, net in resolved.items():
        labels.setdefault(net, []).append(label)

    upstream, drivers, cells = {}, {}, {}
    for match in CELL.finditer(data):
        kind, inst, body = match.groups()
        pins = {p: n.strip() for p, n in PIN.findall(body)}
        if inst in wanted:
            if inst in cells:
                raise ValueError(f"Duplicate STA instance {inst!r}")
            cells[inst] = (kind, pins.copy())
        ff = kind.startswith(b"DFF")
        output = pins.pop(b"QN" if ff else b"Y", None)
        if (output is None or (not pins and not kind.startswith(b"TIE"))
                or len(pins) + 1 != body.count(b"(") or (ff and b"D" not in pins)):
            raise ValueError(f"Unsupported or incomplete cell {inst!r}")
        if output in upstream or output in links or output in primary:
            raise ValueError(f"Multiple drivers for {output!r}")
        upstream[output] = () if ff else tuple(pins.values())
        if output in labels or output == root:
            drivers[output] = inst.decode()
    if not upstream or len(upstream) != data.count(b"_ASAP7_75t_R "):
        raise ValueError("Incomplete flat ASAP7 cell scan")
    if root not in drivers or not upstream[root]:
        raise ValueError("Missing combinational ICU driver")
    cache = {}
    cone(root, root, upstream, links, primary, cache)
    addresses = {}
    for label, net in resolved.items():
        if net not in drivers:
            raise ValueError(f"Missing bank address driver: {label} {net!r}")
        addresses[label] = dict(driver=drivers[net], net=net.decode(),
                                via_icu=cone(net, root, upstream, links, primary, cache))
    counts = {side: sum(entry["via_icu"] for key, entry in addresses.items() if key[0] == side)
              for side in ("w", "e")}
    result = dict(mapped_sha256=digest, gates=len(upstream), icu_driver=drivers[root],
                  bits_checked=len(addresses), bits_from_icu=sum(counts.values()),
                  bits_from_icu_by_side=counts, bank_addr=addresses)
    if host_boundary:
        result["from_icu_without_host_write_ports"] = outside_host(
            resolved, root, upstream, links, primary)
    if reports:
        result["directed_icu"] = {
            corner: inspect_path(info, points, cells, links, root, labels)
            for corner, (info, points) in reports.items()
        }
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("netlist", type=Path)
    parser.add_argument("--sta", type=Path)
    parser.add_argument("--host-boundary", action="store_true")
    print(json.dumps(trace(**vars(parser.parse_args())), indent=2))
