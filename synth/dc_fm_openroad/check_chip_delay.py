"""Structural check for non-inverting hold and reset-span ECOs.

Only named inserted BUFx cells with a single A -> Y path may be collapsed.
Compare all remaining statements of the same OpenROAD Verilog exporter.
"""
import argparse
from hashlib import sha256
from pathlib import Path
import re

NET = rb"lpx_(?:hold|rstspan|trim|drive)_\d+"
CELL = re.compile(rb"BUFx\d+f?_ASAP7_75t_R (" + NET + rb")_src \(\.A\(([^()]+)\),\s+\.Y\(\1\)\)")
# Only the last pad buffer keeps the port name on its Y pin.
# Earlier pads can terminate on a separately checked pad in the same chain.
PAD = re.compile(rb"BUFx12_ASAP7_75t_R (lpx_pad_\d+)_src \(\.A\(\1\),\s+\.Y\((\w+_o(?:\[\d+\])?|lpx_pad_\d+)\)\)")
ALL = rb"(?:" + NET + rb"|lpx_pad_\d+)"
WIRE = re.compile(rb"wire (" + ALL + rb")")
TAP = re.compile(rb"\((" + ALL + rb")\)")


def statements(file):
    rows = [s.strip() for s in file.read_bytes().split(b";")]
    if rows[-1] != b"endmodule" or not rows[0].startswith(b"module groq_lpu_chip_top "):
        raise ValueError("Incomplete chip export")
    return rows


def collapse(rows, count, spur=False):
    # After reshaping the PC and activation cones, compare only the new
    # non-inverting drive buffers to the already-checked fanout netlist.
    if spur:
        net = rb"lpx_spur_\d+"
        cell_re = re.compile(rb"BUFx\d+f?_ASAP7_75t_R (" + net + rb")_src \(\.A\(([^()]+)\),\s+\.Y\(\1\)\)")
        wire_re = re.compile(rb"wire (" + net + rb")")
        tap_re = re.compile(rb"\((" + net + rb")\)")
    else:
        cell_re, wire_re, tap_re = CELL, WIRE, TAP
    driven = {}
    wires = set()
    kept = []
    for row in rows:
        cell = cell_re.fullmatch(row) or (not spur and PAD.fullmatch(row))
        wire = wire_re.fullmatch(row)
        if cell:
            if cell[1] in driven:
                raise ValueError("Multiple drivers")
            driven[cell[1]] = cell[2]
        elif wire:
            if wire[1] in wires:
                raise ValueError("Repeated wire")
            wires.add(wire[1])
        else:
            kept.append(row)
    if set(driven) != wires or len(wires) != count:
        raise ValueError("Unexpected buffer/wire counts " + str((len(driven), len(wires), count)))
    used = set()

    def original(match):
        net = match[1]
        chain = set()
        while net in driven:
            if net in chain:
                raise ValueError("Buffer cycle")
            chain.add(net)
            net = driven[net]
        used.update(chain)
        return b"(" + net + b")"

    result = [tap_re.sub(original, row) if b"lpx_" in row else row for row in kept]
    if used != wires:
        raise ValueError("Dangling delay buffers")
    return sorted(result)


def compare(before, after, count, prior=0, spur=False):
    if not 0 <= prior < count:
        raise ValueError("Expected increasing ECO count")
    reference = collapse(statements(before), prior, spur) if prior else sorted(statements(before))
    candidate = collapse(statements(after), count, spur)
    if reference != candidate:
        raise ValueError("Chip statements differ outside the new buffers")
    print("SPUR_STRUCTURAL_MATCH" if spur else "DELAY_STRUCTURAL_MATCH", count, len(reference), sha256(b";".join(reference)).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("count", type=int)
    parser.add_argument("--prior", type=int, default=0)
    parser.add_argument("--spur", action="store_true")
    args = parser.parse_args()
    compare(args.before, args.after, args.count, args.prior, args.spur)
