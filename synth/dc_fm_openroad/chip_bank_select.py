"""Trace the two active-bank polarities feeding INT8 products before placement."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re

CELL = re.compile(rb"^  (\w+)_ASAP7_75t_R (_\d+_) \((.*?)\n  \);", re.S | re.M)
PIN = re.compile(rb"\.(\w+)\(([^()]+)\)")
BANK = re.compile(rb"\\gen_superlane\[0\]\.u_lpu_core\.mxm_([ew])_active_bank_unused ")
DELAY = re.compile(r"^\s*([0-9.]+)\s+[0-9.]+\s+[\^v] (_\d+_)/(QN|Y) ", re.M)


def trace(path, sta):
    blob = path.read_bytes()
    digest = sha256(blob).hexdigest()
    if (sta / "inputs.log").read_text().splitlines()[4].split()[0] != digest:
        raise ValueError("STA belongs to a different netlist")
    banks = {}
    for m in re.finditer(rb"^  (INV\w+)_ASAP7_75t_R (_\d+_) \(\s+\.A\((_\d+_)\),"
                         rb"\s+\.Y\((\\[^\n()]+_active_bank_unused )\)\s+\);", blob, re.M):
        side = BANK.fullmatch(m[4])
        if side:
            if side[1] in banks:
                raise ValueError("Duplicate bank output")
            banks[side[1]] = (m[2], m[3], m[4])
    if set(banks) != {b'e', b'w'}:
        raise ValueError("Missing bank output or unexpected driver")
    nets = {net for _, neg, pos in banks.values() for net in (neg, pos)}
    drivers = {}
    sinks = {net: Counter() for net in nets}
    if len(nets) != 4:
        raise ValueError("Aliased bank controls")
    for kind, inst, body in (m.groups() for m in CELL.finditer(blob)):
        if not any(net in body for net in nets):
            continue
        for pin, net in PIN.findall(body):
            if net not in nets:
                continue
            if pin in (b"QN", b"Y"):
                if net in drivers:
                    raise ValueError("Multiple control drivers")
                drivers[net] = (kind, inst, pin)
            else:
                sinks[net][kind.decode()] += 1
    roots, paths = {}, {}
    for side, (inv, neg, pos) in banks.items():
        cell, ff, ff_pin = drivers[neg]
        if (not cell.startswith(b"DFF") or ff_pin != b"QN" or
                drivers[pos][1:] != (inv, b"Y") or not sinks[neg] or not sinks[pos]):
            raise ValueError("Invalid active-bank path")
        roots[side.decode()] = dict(
            flop=ff.decode(), inverter=inv.decode(),
            negative=dict(pins=sum(sinks[neg].values()), by_cell=dict(sinks[neg])),
            positive=dict(pins=sum(sinks[pos].values()), by_cell=dict(sinks[pos])))
    for corner in ("tt", "ss"):
        report = (sta / (corner + "_product.rpt")).read_text()
        ff_entry, inv_entry = DELAY.findall(report)[:2]
        if (ff_entry[2], inv_entry[2]) != ("QN", "Y") or "Corner: " + corner not in report:
            raise ValueError("Invalid launch chain or corner")
        side, = [s for s, r in roots.items()
                 if (r["flop"], r["inverter"]) == (ff_entry[1], inv_entry[1])]
        if not report.startswith("Startpoint: " + ff_entry[1] + " "):
            raise ValueError("Incorrect STA startpoint")
        paths[corner] = dict(side=side, qn_ps=float(ff_entry[0]), inverter_ps=float(inv_entry[0]))
    return dict(mapped_sha256=digest, banks=roots, worst_product_launch=paths)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mapped", type=Path)
    parser.add_argument("sta", type=Path)
    args = parser.parse_args()
    print(json.dumps(trace(args.mapped, args.sta), indent=2, sort_keys=True))
