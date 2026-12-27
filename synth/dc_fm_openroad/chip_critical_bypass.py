"""Return selected critical data pins to their pre-buffer drivers.

Use the worst full core setup path from each corner. This is a candidate
generator. Run both STA views, the reset audit and the buffer LEC afterwards.
"""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess

from check_chip_groups import check as timing
from check_chip_trees import BUFFER, LEAF, check as collapse
from chip_bank_select import CELL, PIN
from insert_chip_trees import SYNC_RESETS, bank_roots, insert

SINK = re.compile(rb"^\s*(lpx_eco_n\d+) \(net\)\n"
                  rb"[ \t0-9.]+[\^v] (_\d+_)/([ABCDES]\d*) \(", re.M)


def edits_for_paths(mapped, reports, excluded, budget):
    parent = {dst: src for _, _, src, dst in BUFFER.findall(mapped)}
    loads = Counter(LEAF.findall(mapped))
    requested = defaultdict(set)
    for corner, report in reports.items():
        for wire, inst, pin in SINK.findall(report):
            requested[inst, pin, wire].add(corner)
    by_root = defaultdict(list)
    for cell in CELL.finditer(mapped):
        if cell[1].startswith(b"DFF"):
            continue
        for pin in PIN.finditer(mapped, cell.start(3), cell.end(3)):
            key = cell[2], pin[1], pin[2]
            if key not in requested:
                continue
            corners = sorted(requested.pop(key))
            root = pin[2]
            depth = 0
            while root in parent:
                root = parent[root]
                depth += 1
                if depth > len(parent):
                    raise ValueError("Buffer cycle")
            if depth and root not in excluded:
                by_root[root].append((len(corners), depth, pin.span(2), key, corners))
    if requested:
        raise ValueError("STA pin differs from buffered netlist")
    edits, receipt = [], []
    for root in sorted(by_root):
        count = 0
        for _, depth, (lo, hi), (inst, pin, wire), corners in sorted(by_root[root], reverse=True):
            if count == budget or loads[wire] <= 1:
                continue
            loads[wire] -= 1
            count += 1
            edits.append((lo, hi, root))
            receipt.append(dict(sink=(inst + b"/" + pin).decode(), root=root.decode(),
                                leaf=wire.decode(), depth=depth, corners=corners))
    if not edits:
        raise ValueError("No eligible critical data pin")
    return sorted(edits), receipt


def generate(raw, source, groups, out, budget):
    for name in ("reports", "inputs"):
        subprocess.run(["sha256sum", "--quiet", "-c", name + ".sha256"], cwd=groups, check=True)
    metrics = timing(groups)
    before, mapped = raw.read_bytes(), source.read_bytes()
    if sha256(mapped).hexdigest() != metrics["mapped_sha256"]:
        raise ValueError("STA is for a different buffered map")
    reports = {c: (groups / f"{c}_core_max.rpt").read_bytes() for c in ("tt", "ss")
               if metrics[c]["core_max"]["worst_ps"] < 0}
    old = collapse(before, mapped)
    protected = set(SYNC_RESETS) | set(bank_roots(before))
    edits, pins = edits_for_paths(mapped, reports, protected, budget)
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(before, path.read_bytes())
    if new["outputs"] + len(pins) != old["outputs"] or new["buffers"] != old["buffers"]:
        raise ValueError("Unexpected fanout change")
    result = dict(reference_sha256=old["sha256_before"], input_sha256=old["sha256_after"],
                  mapped_sha256=new["sha256_after"], buffers=new["buffers"],
                  remaining_buffered_pins=new["outputs"], budget_per_root=budget, direct=pins)
    (out / "bypass.json").write_text(json.dumps(result, indent=2) + "\n")
    print("CRITICAL_DATA_PINS", len(pins), new["sha256_after"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("raw", "source", "groups", "out"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--per-root", type=int, choices=(1, 2), default=1)
    args = parser.parse_args()
    generate(args.raw, args.source, args.groups, args.out, args.per_root)
