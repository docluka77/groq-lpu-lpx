"""Explain check_setup endpoints in run_chip_group_sta.sh's flat ASAP7 map.

Usage: python3 -B chip_unconstrained.py NETLIST GROUPS_DIR
Exit 0 means every reported *data pin* was proved constant. A constant D
does not imply constant Q, correct reset release, or verified CDC. Candidate
crossings and all other unresolved pins are reported with nonzero status.
"""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re

if __package__:
    from .chip_mem_cone import CELL, PIN, aliases, resolve
    from .chip_io import KV
else:
    from chip_mem_cone import CELL, PIN, aliases, resolve
    from chip_io import KV

# Same comment-independent constraint fingerprint as run_chip_group_sta.sh.
# It binds the two clock ports, async groups, delays, cases and exceptions.
SDC = "592dc3ffbb961e233de892052dbabfcb148f6a38ffbad0ba99a6e66fb2ba20a1"
CLOCK = {b"clk": "core", b"s_axis_aclk": "host_clk"}
TIES = {b"TIEHIx1": b"H", b"TIELOx1": b"L"}
LITERALS = {b"1'h0": 0, b"1'h1": 1, b"1'b0": 0, b"1'b1": 1}
BUFFER = re.compile(rb"(INV|BUF)x[0-9p]+")
SIMPLE = re.compile(rb"(AND|NAND|OR|NOR|XOR|XNOR)([2-5])x[0-9p]+")


def manifest(data):
    result = {}
    for row in data.decode().splitlines():
        m = re.fullmatch(r"([0-9a-f]{64})  (.+)", row)
        if not m or Path(m[2]).name in result:
            raise ValueError(f"Invalid or ambiguous hash row: {row!r}")
        result[Path(m[2]).name] = m[1]
    return result


def endpoints(text):
    lines = text.splitlines()
    if not lines:
        return []
    m = re.fullmatch(r"Warning: There (?:are|is) (\d+) unconstrained endpoints?\.", lines[0])
    names = [line.strip() for line in lines[1:]]
    if (not m or int(m[1]) != len(names) or len(set(names)) != len(names)
            or any(not re.fullmatch(r"\w+(?:\[\d+\]|/D)?", n) for n in names)):
        raise ValueError("Unexpected, duplicate or incomplete check_setup diagnostics")
    return names


def fold(kind, args):
    """Sound partial constant propagation. None means no proof."""
    if kind in TIES and not args:
        return int(TIES[kind] == b"H")
    unary = BUFFER.fullmatch(kind)
    if unary and set(args) == {b"A"} and args[b"A"] is not None:
        return args[b"A"] ^ int(unary[1] == b"INV")
    simple = SIMPLE.fullmatch(kind)
    if not simple or len(args) != int(simple[2]):
        return None
    op = simple[1]
    values = list(args.values())
    if op in (b"AND", b"NAND"):
        v = 0 if 0 in values else (None if None in values else 1)
    elif op in (b"OR", b"NOR"):
        v = 1 if 1 in values else (None if None in values else 0)
    else:
        v = None if None in values else sum(values) % 2
    return None if v is None else v ^ int(op in (b"NAND", b"NOR", b"XNOR"))


def ports(data, direction):
    result = set()
    for hi, name in re.findall(rb"^  " + direction + rb" (?:\[(\d+):0\] )?(\w+);", data, re.M):
        if hi:
            result.update(name + b"[%d]" % i for i in range(int(hi)+1))
        else:
            result.add(name)
    return result


def inspect(data, names, sdc):
    if (len(re.findall(rb"^module ", data, re.M)) != 1 or
            not re.search(rb"^module groq_lpu_chip_top\(", data, re.M) or
            not data[-64:].rstrip().endswith(b"endmodule")):
        raise ValueError("Expected one complete flat groq_lpu_chip_top export")
    primary, outputs = ports(data, b"input"), ports(data, b"output")
    delays = dict((n, clock.decode()) for clock, n in re.findall(
        rb"^set_(?:input|output)_delay [\d.]+ -clock \[get_clocks \{(\w+)\}\] "
        rb"-add_delay \[get_ports \{([^}]+)\}\]$", sdc, re.M))
    links = aliases(data)
    # Store byte offsets rather than retaining every cell's fan-in dictionary.
    wanted = {n[:-2].encode() for n in names if n.endswith("/D")}
    captures, drivers = {}, {}
    for m in CELL.finditer(data):
        kind, inst, body = m.groups()
        pins = {key: net.strip() for key, net in PIN.findall(body)}
        ff = kind.startswith(b"DFF")
        out = pins.get(TIES.get(kind, b"QN" if ff else b"Y"))
        if (not out or len(pins) != body.count(b"(") or (ff and not {b"D", b"CLK"} <= pins.keys())
                or out in drivers or out in links or out in primary or out in LITERALS):
            raise ValueError(f"Incomplete cell or conflicting driver at {inst!r}")
        drivers[out] = m.start()
        if inst in wanted:
            if not ff or inst in captures:
                raise ValueError(f"Ambiguous or non-DFF endpoint {inst!r}")
            captures[inst] = kind, pins
    if not drivers or len(drivers) != data.count(b"_ASAP7_75t_R ") or primary.intersection(links):
        raise ValueError("Incomplete ASAP7 cell scan or conflicting input alias")

    def cell(net):
        kind, inst, body = CELL.match(data, drivers[net]).groups()
        return kind, inst.decode(), {p: n.strip() for p, n in PIN.findall(body)}

    def domain(net):
        seen = set()
        while True:
            net = resolve(net, links)
            if net in primary:
                return CLOCK.get(net)
            if net not in drivers or net in seen:
                return None
            seen.add(net)
            kind, _, pins = cell(net)
            if not re.fullmatch(rb"BUFx[0-9p]+", kind) or set(pins) != {b"A", b"Y"}:
                return None
            net = pins[b"A"]

    def explain(name):
        sources, proof, values, active = {}, [], {}, set()

        def visit(net):
            net = resolve(net, links)
            if net in LITERALS:
                return LITERALS[net]
            if net in values:
                return values[net]
            if net in active or len(active) > 100 or len(values) > 512:
                raise ValueError(f"Cyclic or excessive cone at {net!r}")
            if net in primary:
                sources[net.decode()] = delays.get(net)
                return None
            if net not in drivers:
                raise ValueError(f"Missing or unknown driver {net!r}")
            kind, inst, pins = cell(net)
            if kind.startswith(b"DFF"):
                sources[inst + "/QN"] = domain(pins[b"CLK"])
                return None  # never propagate a constant through a register
            active.add(net)
            pins.pop(TIES.get(kind, b"Y"))
            args = {p: visit(n) for p, n in pins.items()}
            active.remove(net)
            value = values[net] = fold(kind, args)
            proof.append(dict(cell=inst, kind=kind.decode(), net=net.decode(), value=value,
                              inputs={p.decode(): n.decode() for p, n in pins.items()}))
            return value

        row = dict(endpoint=name, classification="unresolved", sources=sources, gates=proof)
        try:
            if name.endswith("/D"):
                inst = name[:-2].encode()
                if inst not in captures:
                    raise ValueError("Missing endpoint DFF")
                kind, pins = captures[inst]
                target = pins[b"D"]
                capture = domain(pins[b"CLK"])
                row.update(cell_type=kind.decode(), pins={p.decode(): n.decode() for p, n in pins.items()})
            else:
                target = name.encode()
                if target not in outputs:
                    raise ValueError("Not a declared output port")
                capture = delays.get(target)
            row.update(capture_clock=capture, net=target.decode(),
                       resolved_net=resolve(target, links).decode())
            value = row["value"] = visit(target)
            if not capture:
                row["reason"] = "Missing output delay or unknown capture clock"
            elif name in KV:
                row["reason"] = "KV handshake must have timed paths"
            elif value is not None:
                row["classification"] = "constant_gate" if proof else "constant"
            elif (name.endswith("/D") and len(sources) == 1 and None not in sources.values()
                  and capture not in sources.values()
                  and all(BUFFER.fullmatch(g["kind"].encode()) for g in proof)):
                row["classification"] = "possible_cdc_first_stage"
                row["reason"] = "Other asynchronous clock domain, synchronizer chain not proved"
            else:
                row["reason"] = "Nonconstant or unsupported logic, inspect constraints and sources"
        except ValueError as exc:
            row["reason"] = str(exc)
        return row

    rows = [explain(n) for n in names]
    unresolved = [r["endpoint"] for r in rows if r["classification"] not in ("constant", "constant_gate")]
    return dict(reported=len(rows), counts=dict(Counter(r["classification"] for r in rows)),
                constant_endpoints=len(rows)-len(unresolved), unresolved=unresolved,
                endpoints=rows, cells=len(drivers))


def audit(netlist, groups):
    reports = manifest((groups / "reports.sha256").read_bytes())

    def verified(path, hashes):
        data = path.read_bytes()
        if hashes.get(path.name) != sha256(data).hexdigest():
            raise ValueError(f"Unbound or modified file: {path.name}")
        return data

    inputs = manifest(verified(groups / "inputs.sha256", reports))
    if next(iter(inputs), None) != netlist.name or not netlist.name.endswith(".v"):
        raise ValueError("Expected mapped Verilog as first STA input")
    sdc = verified(groups / "map.sdc", inputs)
    if sha256(b"".join(line for line in sdc.splitlines(keepends=True)
                       if not line.startswith(b"#"))).hexdigest() != SDC:
        raise ValueError("Unrecognized group STA constraints")
    log = verified(groups / "sta.log", reports).decode()
    if log.splitlines().count("ASAP7_GROUP_STA_DONE") != 1 or re.search(r"^Error[: ]", log, re.M):
        raise ValueError("Failed or incomplete STA")
    names = endpoints(verified(groups / "coverage.rpt", reports).decode())
    result = inspect(verified(netlist, inputs), names, sdc)
    return dict(mapped_sha256=inputs[netlist.name], inputs_sha256=reports["inputs.sha256"],
                coverage_sha256=reports["coverage.rpt"], sdc_sha256=inputs["map.sdc"],
                scope="Reported data pins only. No Q stability, CDC, recovery or removal signoff.",
                **result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("netlist", type=Path)
    parser.add_argument("groups", type=Path)
    args = parser.parse_args()
    try:
        output = audit(args.netlist, args.groups)
    except (ValueError, OSError) as error:
        print(json.dumps(dict(error=str(error))))
        raise SystemExit(2)
    print(json.dumps(output, indent=2))
    raise SystemExit(int(bool(output["unresolved"])))
