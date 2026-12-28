"""Lift the OR2 control inputs feeding bank-address bits, preserving polarity."""
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from check_chip_trees import BUFFER, check as collapse
from chip_bank_select import PIN
from chip_imem_compare import verify
from group_chip_slacks import require
from insert_chip_trees import SYNC_RESETS, bank_roots, insert

GATE = re.compile(rb"^  (OR2x2|OA31x2)_ASAP7_75t_R (_\d+_) \((.*?)\n  \);", re.M | re.S)
ADDR = re.compile(rb"\\gen_superlane\[0\]\.u_lpu_core\.u_mem_([ew])\.gen_banks\[(\d+)\]\.bank_addr \[(\d+)\]")


def plan(mapped, protected):
    drivers = {dst: (master, src) for master, _, src, dst in BUFFER.findall(mapped)}
    inputs, goals = {}, {}
    for cell in GATE.finditer(mapped):
        pins = {p[1]: p for p in PIN.finditer(mapped, cell.start(3), cell.end(3))}
        y = pins[b"Y"][2]
        if cell[1] == b"OR2x2":
            if pins[b"B"][2] in drivers:
                require(y not in inputs, "Duplicate intermediate")
                inputs[y] = (cell[2], pins[b"B"])
        else:
            match = ADDR.fullmatch(y)
            if match:
                key = match.groups()
                require(key not in goals, "Duplicate bank address")
                goals[key] = pins[b"B1"][2]
    expected = {(s, b, j) for s in (b"e", b"w") for b in (b"1", b"2") for j in (b"0", b"1", b"2")}
    require(set(goals) == expected, "Unexpected bank-address mapping")
    groups = defaultdict(set)
    edits, report = [], []
    for key, wire in sorted(goals.items()):
        require(wire in inputs, "Missing buffered OR2")
        inst, pin = inputs[wire]
        leaf = pin[2]
        kind, parent = drivers[leaf]
        require(kind == b"BUFx10" and parent in drivers, "Missing leaf or parent")
        driver, root = drivers[parent]
        require(driver == b"BUFx5" and root not in drivers and root not in protected, "Invalid root")
        groups[key[:2]].add((parent, root))
        edits.append((*pin.span(2), parent))
        report.append(dict(side=key[0].decode(), bank=int(key[1]), bit=int(key[2]), sink=inst.decode()+"/B",
                           root=root.decode(), leaf=leaf.decode(), tap=parent.decode()))
    require(len({e[0] for e in edits}) == 12 and all(len(x) == 1 for x in groups.values())
            and len({p["root"] for p in report}) == 4, "Expected three distinct inputs per bank")
    return sorted(edits), report


def generate(raw, source, groups, out):
    verify(groups)
    ref = json.loads((groups / "groups.json").read_text())
    before, mapped = raw.read_bytes(), source.read_bytes()
    require(sha256(mapped).hexdigest() == ref["mapped_sha256"] ==
            (groups / "inputs.sha256").read_text().split()[0], "Wrong input map")
    old = collapse(before, mapped)
    edits, taps = plan(mapped, set(SYNC_RESETS) | set(bank_roots(before)))
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(before, path.read_bytes())
    require(new["outputs"] == old["outputs"] and new["buffers"] == old["buffers"],
            "Unexpected fanout change")
    receipt = dict(reference_sha256=old["sha256_before"], input_sha256=old["sha256_after"],
                   mapped_sha256=new["sha256_after"], buffers=new["buffers"], taps=taps,
                   remaining_buffered_pins=new["outputs"], direct=[])
    (out / "bypass.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print("BANK_ADDRESS_TAPS", len(taps), new["sha256_after"])


if __name__ == "__main__":
    generate(*map(Path, sys.argv[1:]))
