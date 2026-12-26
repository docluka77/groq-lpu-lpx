"""Trace the six APB zero-sum bits through the flat ASAP7 export.

Fail on a missing driver rather than interpreting unfamiliar cells or
aliases as timing cut points. Only primary inputs, literals and DFF QN
outputs are permitted leaves. These checks concern structural paths.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re

CELL = re.compile(rb"\s*(\w+)_ASAP7_75t_R (_\d+_) \(")
PIN = re.compile(rb"\.(\w+)\(([^()]+)\)")
ACT = re.compile(rb"\\gen_superlane\[0\]\.u_lpu_core\.mxm_([ew])_act_data \[(\d+)\]")


def inspect(mapped):
    data = mapped.read_bytes()
    digest = sha256(data).hexdigest()
    primary = set(re.findall(rb"^  input (?:\[\d+:0\] )?(\w+);", data, re.M))
    drivers = {}
    cells = 0
    for row in data.split(b";"):
        cell = CELL.match(row)
        if not cell:
            continue
        cells += 1
        pins = dict(PIN.findall(row))
        ff = cell[1].startswith(b"DFF")
        output = pins.pop(b"QN" if ff else b"Y")
        if output in drivers:
            raise ValueError("Multiply driven " + repr(output))
        drivers[output] = () if ff else tuple(pins.values())

    expected = {(s, n) for s in (b"e", b"w") for n in range(128)}
    available = {(m[1], int(m[2])) for name in drivers if (m := ACT.fullmatch(name))}
    if available != expected:
        raise ValueError("Incomplete activation bus")
    todo = [f"csr_prdata_o[{b}]".encode() for b in range(24, 30)]
    visited = set()
    while todo:
        name = todo.pop()
        if name in visited:
            continue
        visited.add(name)
        if name in drivers:
            todo.extend(drivers[name])
        elif name.split(b"[")[0] not in primary and name not in (b"1'h0", b"1'h1"):
            raise ValueError("Unknown leaf " + repr(name))
    hits = {(m[1], int(m[2])) for name in visited if (m := ACT.fullmatch(name))}
    return dict(mapped_sha256=digest, standard_cells=cells,
                activation_bits_in_apb_fanin={s.decode(): sum(side == s for side, _ in hits)
                                              for s in (b"w", b"e")})


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mapped", type=Path)
    print(json.dumps(inspect(ap.parse_args().mapped), indent=2))
