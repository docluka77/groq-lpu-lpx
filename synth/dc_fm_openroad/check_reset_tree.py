"""Compare two OpenROAD flat chip exports modulo non-inverting reset buffers.

This is a structural check for this export format, independent of STA. Keep
all other statements, including clock buffers, ties, logic, assigns and IO.
"""
import argparse
from collections import defaultdict
from hashlib import sha256
from pathlib import Path
import re

ROOT = b"core_rst_n"
BUF = re.compile(rb"BUFx\d+f?_ASAP7_75t_R (\w+) \(\.A\((\w+)\),\s+\.Y\((\w+)\)\)")
WIRE = re.compile(rb"wire (\w+)")
PIN = re.compile(rb"\.(\w+)\((\w+)\)")
DRIVER = b"AO21x2_ASAP7_75t_R _1405931_ "


def canonical(netlist, expected_buffers, driver=DRIVER, expected_leaves=64023):
    statements = [s.strip() for s in netlist.read_bytes().split(b";")]
    if statements[-1] != b"endmodule" or not statements[0].startswith(b"module groq_lpu_chip_top "):
        raise ValueError("Incomplete chip export")
    edges = defaultdict(list)
    for i, text in enumerate(statements):
        if text.startswith(b"BUFx"):
            m = BUF.fullmatch(text)
            if m:
                edges[m[2]].append((i, m[3]))
    nets = {ROOT}
    todo = [ROOT]
    omit = set()
    while todo:
        for i, child in edges[todo.pop()]:
            if child in nets:
                raise ValueError("Duplicate driver or cycle")
            nets.add(child)
            omit.add(i)
            todo.append(child)
    if len(omit) != expected_buffers:
        raise ValueError("Unexpected reset buffer count " + str(len(omit)))

    def rename(m):
        if m[2] in nets:
            return b"." + m[1] + b"(" + ROOT + b")"
        return m[0]

    result = []
    leaves = drivers = wires = 0
    for i, text in enumerate(statements):
        if i in omit:
            continue
        if text.startswith(b"wire "):
            w = WIRE.fullmatch(text)
            if w and w[1] != ROOT and w[1] in nets:
                wires += 1
                continue
        if b"(" in text:
            text = PIN.sub(rename, text)
            if text.startswith(driver) and b".Y(core_rst_n)" in text:
                drivers += 1
            else:
                leaves += text.count(b"(core_rst_n)")
        result.append(text)
    if drivers != 1 or leaves != expected_leaves or wires != expected_buffers:
        raise ValueError("Invalid reset drivers, sinks or wires " + str((drivers, leaves, wires)))
    print(netlist.name, "buffers", len(omit), "leaves", leaves, "statements", len(result))
    return sorted(result)


def compare(before, after, driver=DRIVER, leaves=64023, original=1770):
    reference = canonical(before, original, driver, leaves)
    candidate = canonical(after, 5461, driver, leaves)
    if reference != candidate:
        raise ValueError("Chip statements differ outside the reset buffer tree")
    print("RESET_STRUCTURAL_MATCH", sha256(b";".join(reference)).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    compare(args.before, args.after)
