"""Buffer hot data nets in the flattened single-superlane Yosys map.

Keep original drivers, inverter polarities, state elements and endpoints.
This topology is a placement seed. Sink order follows mapped cell order.
"""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re

from chip_bank_select import CELL, PIN, BANK

PREFIX = b"lpx_eco_"
HEAD = b"  wire _0000000_;\n"
INPUT = re.compile(rb"(?:A|B|C|D|E|S)\d*")
NET = re.compile(rb"(?:_\d+_(?:\[\d+\])?|[a-zA-Z][a-zA-Z0-9_]*(?:\[\d+\])?|\\[\w.\[\]$]+ (?:\[\d+\])?)")


SYNC_RESETS = {b"core_rst_n": "core_reset", b"aon_rst_n": "aon_reset",
               b"\\gen_axis_cdc_bridge.u_axis_bridge.gen_async_cdc.u_cdc_fifo.wr_rst_n ": "axis_reset"}


def bank_roots(data):
    inv = re.compile(rb"^  INVx1_ASAP7_75t_R (_\d+_) \(\s+\.A\((_\d+_)\),"
                     rb"\s+\.Y\((\\[^\n()]+_active_bank_unused )\)\s+\);", re.M)
    roots = {}
    for instance, neg, pos in inv.findall(data):
        side = BANK.fullmatch(pos)
        if side:
            stem = side[1].decode()
            roots[neg] = (stem + "_n", instance)
            roots[pos] = (stem + "_p", None)
    if {key for key, _ in roots.values()} != {"e_n", "w_n", "e_p", "w_p"}:
        raise ValueError("Expected both polarities of both MXM selectors")
    return roots


def collect(data, roots):
    loads = defaultdict(list)
    from chip_control_cones import data_inputs
    sources = {net: "input:" + net.decode() for net in data_inputs(data) & roots.keys()}
    for match in CELL.finditer(data):
        for pin in PIN.finditer(data, match.start(3), match.end(3)):
            port, net = pin.groups()
            if net not in roots:
                continue
            if port in (b"QN", b"Y"):
                if net in sources:
                    raise ValueError("Multiple drivers")
                sources[net] = match[2].decode() + "/" + port.decode()
            elif not (INPUT.fullmatch(port) or (net in SYNC_RESETS and port in (b"RESETN", b"SETN"))):
                raise ValueError("Unsupported control, clock or reset pin " + str(pin[0]))
            elif (match[2], port) != (roots[net][1], b"A"):
                loads[net].append(pin.span(2))
    for net, (tag, _) in roots.items():
        if net not in sources or not loads[net] or not NET.fullmatch(net):
            raise ValueError("Invalid, missing or unloaded root " + tag + " " + repr(net))
    return sources, loads


def groups(items, count):
    n = len(items)
    for i in range(count):
        yield items[i*n//count:(i+1)*n//count]


def plan(data, roots, width, branch, taper=False, control_taper=False):
    if PREFIX in data or data.count(HEAD) != 1 or b"module groq_lpu_chip_top(" not in data:
        raise ValueError("Expected a fresh Yosys chip map")
    sources, loads = collect(data, roots)
    wires, cells, edits = [], [], []
    info = {}
    for net, (tag, bypass) in sorted(roots.items()):
        sinks = loads[net]
        start = len(cells)
        if len(sinks) < 2:
            raise ValueError("Degenerate tree")
        leaves = (len(sinks) + width - 1) // width
        levels = [leaves]
        while levels[-1] > branch:
            levels.append((levels[-1] + branch - 1) // branch)
        masters = [b"BUFx4"] * len(levels)
        if control_taper and tag.startswith("control_"):
            masters = [b"BUFx5"] * (len(levels)-1) + [b"BUFx10"]
        if taper and tag in ("e_n", "w_n", "e_p", "w_p"):
            if len(sinks) != (2183 if bypass else 2181):
                raise ValueError("Bank taper requires the characterized FF map load counts")
            # The negative branch shares QN with the existing inverter.
            # Reduce QN loading and increase drive toward the leaves.
            levels = [104, 18, 2] if bypass else [104, 15, 3]
            masters = [b"BUFx5", b"BUFx10", b"BUFx12f"]
            leaves = levels[0]
        parents = [net]
        for count, master in zip(reversed(levels), masters):
            layer = []
            for parent, outputs in zip(parents, groups(range(count), len(parents))):
                for _ in outputs:
                    index = str(len(cells)).encode()
                    dest = PREFIX + b"n" + index
                    inst = PREFIX + b"b" + index
                    wires.append(b"  wire " + dest + b";\n")
                    cells.append(b"  " + master + b"_ASAP7_75t_R " + inst + b" (\n    .A(" +
                                 parent + b"),\n    .Y(" + dest + b")\n  );\n")
                    layer.append(dest)
            parents = layer
        for dest, chunk in zip(parents, groups(sinks, leaves)):
            edits.extend((lo, hi, dest) for lo, hi in chunk)
        info[tag] = dict(net=net.decode(), source=sources[net], pins=len(sinks),
                         bypass_inverter=bypass.decode() if bypass else None,
                         source_loads=levels[-1] + int(bool(bypass)),
                         buffers=len(cells)-start, layers=list(reversed(levels)),
                         masters=[m.decode() for m in masters])
    # Do not reprint the original design. Change exact input spans only.
    first = CELL.search(data).start()
    edits.extend([(data.index(HEAD), data.index(HEAD), b"".join(wires)),
                  (first, first, b"".join(cells))])
    return sorted(edits), info


def insert(data, path, edits):
    last = 0
    with path.open("xb") as out:
        for lo, hi, new in edits:
            if lo < last:
                raise ValueError("Overlapping connection edits")
            out.write(memoryview(data)[last:lo])
            out.write(new)
            last = hi
        out.write(memoryview(data)[last:])


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mapped", type=Path)
    ap.add_argument("out", type=Path)
    ap.add_argument("--leaf", type=int, default=16)
    ap.add_argument("--branch", type=int, default=6)
    ap.add_argument("--row-inputs", action="store_true", help="Also cover the 64 registered fetch feedback cones")
    ap.add_argument("--cone-limit", type=int, help="Also buffer high-load product and control nets")
    ap.add_argument("--all-data", action="store_true",
                    help="Also cover loaded input, combinational and QN data nets and all three synced resets")
    ap.add_argument("--bank-taper", action="store_true", help="Fixed three-stage drive sizing on the four bank trees")
    ap.add_argument("--control-taper", action="store_true", help="Use higher drive for the auxiliary data trees")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--core-reset", action="store_true", help="Also distribute core_rst_n")
    mode.add_argument("--reset-only", action="store_true", help="Core reset tree alone as a control")
    args = ap.parse_args()
    if args.all_data and (not args.core_reset or args.cone_limit is None):
        ap.error("All-data coverage requires --core-reset and --cone-limit")
    if args.row_inputs and args.cone_limit is None:
        ap.error("Row coverage requires a cone limit")
    if args.reset_only and (args.cone_limit is not None or args.bank_taper):
        ap.error("Reset-only mode cannot include data cones")
    if not 2 <= args.leaf <= 64 or not 2 <= args.branch <= 16:
        ap.error("Expected leaf 2..64 and branch 2..16")
    if args.control_taper and args.cone_limit is None:
        ap.error("Control sizing requires a cone limit")
    data = args.mapped.read_bytes()
    targets = {} if args.reset_only else bank_roots(data)
    if args.reset_only or args.core_reset:
        targets[b"core_rst_n"] = ("core_reset", None)
    if args.all_data:
        targets.update({net: (name, None) for net, name in SYNC_RESETS.items()})
    if args.cone_limit is not None:
        if args.cone_limit <= args.leaf:
            ap.error("Additional roots must exceed leaf width")
        from chip_control_cones import select
        row_cells = []
        if args.row_inputs:
            from chip_fetch_paths import locate
            row_cells = locate(args.mapped)["row"]
        selected = select(data, args.cone_limit, row_cells, all_data=args.all_data)
        for n, net in enumerate(sorted(selected)):
            targets.setdefault(net, ("control_%04d" % n, None))
    edits, roots = plan(data, targets, args.leaf, args.branch, args.bank_taper, args.control_taper)
    if args.cone_limit is not None:
        for key, info in roots.items():
            if key.startswith("control_"):
                count, groups = selected[info["net"].encode()]
                if count != info["pins"]:
                    raise ValueError("Control endpoint mismatch")
                info["cones"] = groups
    args.out.mkdir()
    path = args.out / "groq_lpu_chip_top_mapped.v"
    insert(data, path, edits)
    result = dict(reference_sha256=sha256(data).hexdigest(), mapped_sha256=sha256(path.read_bytes()).hexdigest(),
                  leaf=args.leaf, branch=args.branch, cone_limit=args.cone_limit, bank_taper=args.bank_taper,
                  control_taper=args.control_taper, roots=roots)
    if args.row_inputs:
        result["row_inputs"] = True
    if args.all_data:
        result["all_data"] = True
    (args.out / "trees.json").write_text(json.dumps(result, indent=2) + "\n")
    print("CHIP_TREE_INSERTED", len(roots), sum(s["pins"] for s in roots.values()),
          sum(s["buffers"] for s in roots.values()), result["mapped_sha256"])
