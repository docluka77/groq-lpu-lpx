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


# Yosys removes the FIFO array names. Recover each write mux by evaluating
# its mapped D cone with the actual active-low QN as the hold input. No
# placement, cell-number ordering, or total-DFF heuristic identifies a row.
PAYLOAD = {b"s_axis_tdata[%d]" % i for i in range(128)}
FIELDS = PAYLOAD | {b"s_axis_tlast", b"s_axis_tuser[0]", b"s_axis_tuser[1]"}
PARITY = {frozenset(b"s_axis_tdata[%d]" % (8*i+j) for j in range(8)): b"parity[%d]" % i
          for i in range(16)}
SYNC = FIFO.rsplit(b"u_cdc_fifo.", 1)[0] + b"u_wr_rst_sync."
HOST_CONTROL = {FIFO + name + b" [%d]" % i
                for name, width in ((b"wr_bin_next", 4), (b"wr_gray_next", 3),
                                    (b"rd_gray_q", 3), (b"rd_gray_sync1_q", 4))
                for i in range(width)} | {FIFO + b"rd_bin_q [3]", FIFO + b"wr_full_next",
                                          SYNC + b"sync_ff_q", b"1'h1"}

# Parallel truth tables: valid, ready, three address bits, stored Q, up to
# eight independent byte inputs. Valid is the FIFO's reset-qualified input.
MASK = (1 << (1 << 14)) - 1
VARS = [(MASK // ((1 << (1 << i)) + 1)) << (1 << i) for i in range(14)]


def gate(kind, pins, value):
    """Evaluate only identified ASAP7 functions. Reject unreviewed cells."""
    op = kind.split(b"x", 1)[0]
    if op in (b"BUF", b"INV") and set(pins) == {b"A"}:
        return value(pins[b"A"]) ^ (MASK if op == b"INV" else 0)
    simple = re.fullmatch(rb"(N?AND|N?OR|XN?OR)([2-5])", op)
    if simple:
        fun, size = simple.groups()
        keys = [bytes([65+i]) for i in range(int(size))]
        require(set(pins) == set(keys), f"Unexpected {kind!r} pins")
        x = value(pins[keys[0]])
        for key in keys[1:]:
            y = value(pins[key])
            x = x ^ y if fun.startswith(b"X") else x & y if fun.endswith(b"AND") else x | y
        return x ^ (MASK if fun in (b"NAND", b"NOR", b"XNOR") else 0)
    if op in (b"AO21", b"AOI21", b"OA21", b"OAI21") and set(pins) == {b"A1", b"A2", b"B"}:
        a, b, c = (value(pins[p]) for p in (b"A1", b"A2", b"B"))
        x = ((a & b) | c) if op.startswith(b"A") else ((a | b) & c)
        return x ^ (MASK if b"I" in op else 0)
    raise ValueError(f"Unsupported FIFO cone cell {kind!r}")


def fifo_storage(host, driver):
    """Return exact row width and endpoint membership, including hold and write checks."""
    control = {p[b"D"]: p[b"QN"] for p in host.values() if p[b"D"] in HOST_CONTROL}
    require(set(control) == HOST_CONTROL and len(host) in (18 + 8*131, 18 + 8*147),
            "Unexpected FIFO controls or host register count")
    base = {FIFO + b"wr_valid_i": VARS[0], control[FIFO + b"wr_full_next"]: VARS[1]}
    enables = []
    for i in range(3):
        base[control[FIFO + b"wr_bin_next [%d]" % i]] = MASK ^ VARS[i+2]
    for row in range(8):
        en = VARS[0] & VARS[1]
        for i in range(3):
            en &= VARS[i+2] if (row >> i) & 1 else MASK ^ VARS[i+2]
        enables.append(en)

    rows = [dict() for _ in range(8)]
    storage = set()
    for ep, flop in host.items():
        if flop[b"D"] in HOST_CONTROL:
            continue
        require(set(flop) == {b"CLK", b"D", b"QN", b"SETN", b"RESETN"} and
                flop[b"CLK"] == b"s_axis_aclk" and cu.LITERALS.get(flop[b"SETN"]) == 1,
                f"Unexpected FIFO storage pins at {ep}")
        rst = flop[b"RESETN"]
        visited = set()
        while rst != FIFO + b"wr_rst_n":
            require(rst not in visited, f"FIFO reset cycle at {ep}")
            visited.add(rst)
            kind, pins = driver(rst)
            require(kind.startswith(b"BUFx") and set(pins) == {b"A"}, f"Wrong FIFO reset at {ep}")
            rst = pins[b"A"]

        sources, active = {}, set()
        values = dict(base)
        values[flop[b"QN"]] = MASK ^ VARS[5]

        def value(net):
            if net in values:
                return values[net]
            if net in cu.LITERALS:
                return MASK if cu.LITERALS[net] else 0
            if net in FIELDS:
                require(len(sources) < 8, f"Too many FIFO inputs at {ep}")
                sources[net] = VARS[6 + len(sources)]
                values[net] = sources[net]
            else:
                require(net not in active and len(active) < 32, f"FIFO cycle or excessive depth at {ep}")
                active.add(net)
                kind, pins = driver(net)
                values[net] = gate(kind, pins, value)
                active.remove(net)
            return values[net]

        actual = value(flop[b"D"])
        field = next(iter(sources)) if len(sources) == 1 else PARITY.get(frozenset(sources))
        require(field is not None, f"Not a payload field or aligned parity byte at {ep}")
        data = 0
        for x in sources.values():
            data ^= x
        matches = [i for i, en in enumerate(enables) if actual == ((en & data) | (~en & VARS[5]))]
        require(len(matches) == 1, f"Invalid FIFO write, hold or parity at {ep}")
        row = rows[matches[0]]
        require(field not in row, f"Duplicate FIFO field {field!r} in row {matches[0]}")
        row[field] = ep
        storage.add(ep)

    fields = set(rows[0])
    require(fields in (FIELDS, FIELDS | set(PARITY.values())) and all(set(r) == fields for r in rows)
            and len(host) == len(HOST_CONTROL) + len(storage), "Incomplete or mixed FIFO rows")
    return len(fields), storage


def fifo_drivers(data):
    # cu.audit has already rejected duplicate drivers. Retain offsets only.
    offsets = {m[1].strip(): m.start() for m in re.finditer(rb"^    \.Y\(([^()]+)\)", data, re.M)}

    def driver(net):
        require(net in offsets, f"Unrecognized FIFO cone input {net!r}")
        start = data.rfind(b"_ASAP7_75t_R ", 0, offsets[net])
        m = cu.CELL.match(data, data.rfind(b"\n", 0, start) + 1)
        require(m and m.start() <= offsets[net] < m.end(), f"Invalid FIFO cell at {net!r}")
        pins = {k: v.strip() for k, v in cu.PIN.findall(m[3])}
        require(pins.pop(b"Y", None) == net, f"Wrong FIFO driver at {net!r}")
        return m[1], pins

    return driver


def registers(data):
    domains, qn, inputs, inv = {}, {}, {}, {}
    bits, host = [], {}
    for cell in CELLS.finditer(data):
        kind, name, body = cell.groups()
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
        if domains[ep] == "host_clk":
            host[ep] = pins
        d = pins[b"D"]
        if d.startswith(DOT):
            pin = re.fullmatch(rb"\[(\d+)\]", d[len(DOT):])
            require(pin and domains[ep] == "core", f"Invalid DOT input {d!r}")
            bits.append(int(pin[1]))
        if d.startswith(FIFO):
            inputs.setdefault(d, []).append(ep)
    width = dot_registers(data, bits)
    fifo_width, storage = fifo_storage(host, fifo_drivers(data))
    # The old 87504 non-DOT registers included 8 rows of 131 FIFO bits.
    require(len(qn) == len(domains) == 87504 - 8*131 + 8*fifo_width + width, "Incorrect DFF census")
    return domains, qn, inputs, inv, width, fifo_width, storage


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
    domains, qn, ports, inv, dot_width, fifo_width, storage = registers(data)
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
    require(storage <= groups["host_clk"], "FIFO storage missing from timed host captures")
    timed = groups["core"] | groups["host_clk"]
    cdc = crossings(domains, qn, ports, inv, timed)
    partition(domains, groups, tied, cdc)
    return dict(mapped_sha256=constants["mapped_sha256"], inputs_sha256=constants["inputs_sha256"],
                sdc_sha256=constants["sdc_sha256"], coverage_sha256=constants["coverage_sha256"],
                report_sha256=hashes, total=len(domains), dff_d=len(qn), outputs=len(outputs),
                dot_sum_registers=dot_width, fifo_rows=8, fifo_width=fifo_width,
                fifo_storage_dff=len(storage), fifo_parity_dff=8*(fifo_width-131),
                fifo_scope="Host D cones and reset only. Does not verify read ordering or CDC timing.",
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
