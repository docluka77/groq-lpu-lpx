"""Extract the low PC bits and MXM operand cones, preserving sink polarity.

Normalize only named, unary ASAP7 paths below the declared roots. Every
other statement (including the source and sink cells) must match after
the two exports are reduced to their signed connectivity.
"""
import argparse
from collections import defaultdict
from hashlib import sha256
from pathlib import Path
import re

from chip_pc_paths import pc_registers

ACT = re.compile(rb"\.Y\(\\gen_superlane\[0\]\.u_lpu_core\.mxm_([ew])_act_data \[(\d+)\]\)")
UNARY = re.compile(rb"(BUF|INV|CKINVDC)x\d+f?_ASAP7_75t_R (\w+) \(\.A\(([^()]+)\),\s+\.Y\(([^()]+)\)\)")
PIN = re.compile(rb"\.(\w+)\(([^()]+)\)")
SIMPLE = re.compile(rb"\w+")


def roots(mapped):
    pcs = pc_registers(mapped)
    names = {k.encode(): (v, b"QN") for k, v in pcs.items() if v % 16 < 3}
    for row in mapped.read_bytes().split(b";"):
        if b"_act_data " in row:
            m = ACT.search(row)
            if m:
                cell, name, _ = row.split(None, 2)
                if not cell.startswith(b"OR") or name in names:
                    raise ValueError("Unexpected MXM source")
                names[name] = (128 + (m[1] == b"w") * 128 + int(m[2]), b"Y")
    if len(names) != 280 or {i for i, _ in names.values()} != {
            i for i in range(384) if i >= 128 or i % 16 < 3}:
        raise ValueError("Incomplete PC or operand coverage")
    return names


def extract(netlist, names, manifest=None):
    rows = [x.strip() for x in netlist.read_bytes().split(b";")]
    if not rows[0].startswith(b"module groq_lpu_chip_top ") or rows[-1] != b"endmodule":
        raise ValueError("Invalid chip export")
    children = defaultdict(list)
    anchors = {}
    for idx, row in enumerate(rows):
        if row.startswith((b"BUF", b"INV", b"CKINVDC")):
            m = UNARY.fullmatch(row)
            if m:
                children[m[3]].append((idx, m[2], m[4], m[1] != b"BUF"))
        elif row.startswith((b"DFF", b"OR")):
            name = row.split(None, 2)[1]
            if name in names:
                key, pin = names[name]
                if key in anchors:
                    raise ValueError("Duplicate fanout source")
                [net] = [n for p, n in PIN.findall(row) if p == pin]
                anchors[key] = (name, pin, net)
    if len(anchors) != len(names):
        raise ValueError("Lost fanout source")
    signed = {}
    omit = set()
    branches = defaultdict(list)
    retained = {}
    for key, (_, _, root) in anchors.items():
        todo = [(root, 0)]
        while todo:
            n, polarity = todo.pop()
            if n in signed:
                raise ValueError("Overlap or cycle")
            signed[n] = (key, polarity)
            for idx, inst, dst, inv in children.get(n, ()):
                if inv and key >= 128:
                    continue
                if not SIMPLE.fullmatch(dst):
                    if key >= 128 or key in retained or not inv or not dst.endswith(
                            b".pc_sl [" + str(key).encode() + b"]"):
                        raise ValueError("Unexpected bus " + repr(dst))
                    retained[key] = inst
                omit.add(idx)
                branches[key].append(inst)
                todo.append((dst, polarity ^ int(inv)))
    wires = {n for n in signed if SIMPLE.fullmatch(n)} - {a[2] for a in anchors.values()}
    result = []
    sinks = defaultdict(list)
    for idx, row in enumerate(rows):
        if idx in omit:
            continue
        if row.startswith(b"wire ") and row[5:] in wires:
            wires.remove(row[5:])
            continue
        if b"(" in row:
            def replace(m):
                pin, n = m.groups()
                if n not in signed:
                    return m[0]
                key, polarity = signed[n]
                inst = row.split(None, 2)[1]
                if inst == anchors[key][0] and pin == anchors[key][1]:
                    return m[0]
                if not SIMPLE.fullmatch(inst) or pin in (b"QN", b"Y", b"CLK"):
                    raise ValueError("Invalid fanout endpoint " + repr(row))
                sinks[(key, polarity)].append((inst, pin))
                return b"." + pin + b"(@%d:%d)" % (key, polarity)
            row = PIN.sub(replace, row)
        result.append(row)
    if wires or len(retained) != 24 or not all(sinks[(k, 0)] for k in anchors):
        raise ValueError("Missing fanout wires, PC signals or leaves " + repr(list(wires)[:3]))
    if manifest:
        def words(values):
            return " ".join(x.decode() for x in values)
        with manifest.open("w") as fp:
            for k, (inst, pin, _) in sorted(anchors.items()):
                fields = [str(k), inst.decode(), pin.decode(), retained.get(k, b"NONE").decode(),
                          "{" + words(branches[k]) + "}"]
                for pol in (0, 1):
                    fields.append("{" + words(x for pair in sorted(sinks[k, pol]) for x in pair) + "}")
                print("fanout_tree", *fields, file=fp)
    print("FANOUT", "roots", len(anchors), "unary", len(omit),
          "leaves", sum(map(len, sinks.values())), "inverted", sum(len(sinks[k, 1]) for k in anchors))
    return sorted(result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mapped", type=Path)
    parser.add_argument("before", type=Path)
    choice = parser.add_mutually_exclusive_group(required=True)
    choice.add_argument("--manifest", type=Path)
    choice.add_argument("--after", type=Path)
    args = parser.parse_args()
    sources = roots(args.mapped)
    expected = extract(args.before, sources, args.manifest)
    if args.after:
        actual = extract(args.after, sources)
        if expected != actual:
            raise ValueError("Chip connectivity or polarity changed")
        print("FANOUT_STRUCTURAL_MATCH", len(expected), sha256(b";".join(expected)).hexdigest())
