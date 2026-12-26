"""Supply NIM deskew flop names to Formality without constraining behavior.

The sequential map keeps the RTLIL cell identity. Check the two Verilog
renderings gate by gate, including a bijection on pin nets, before linking
those cell identities to the short names used by the unmodified gate file.
"""
import argparse
import json
from pathlib import Path
import re


def gates(path):
    text = path.read_text()
    instances = re.findall(r"^  (\w+_ASAP7_75t_R) (\S+) +\(\n(.*?)^  \);", text, re.M | re.S)
    if not instances or len(instances) != text.count("_ASAP7_75t_R "):
        raise ValueError(f"Incomplete ASAP7 gate extraction from {path}")
    for kind, name, wires in instances:
        pins = re.findall(r"^    \.(\w+)\((\S+) *\),?$", wires, re.M)
        if not pins or len(pins) != len(wires.splitlines()):
            raise ValueError(f"Unsupported gate pin list at {name}")
        yield kind, name.lstrip("\\"), pins


def aliases(long, short):
    ffs, forward, reverse = {}, {}, {}
    for (a, x, p), (b, y, q) in zip(gates(long), gates(short), strict=True):
        if a != b or not re.fullmatch(r"_\d+_", y):
            raise ValueError(f"Gate alignment failed for {x}, {y}")
        for (pin, src), (other, dst) in zip(p, q, strict=True):
            if (pin != other or forward.setdefault(src, dst) != dst
                    or reverse.setdefault(dst, src) != src or (not src.startswith("\\") and src != dst)):
                raise ValueError(f"Inconsistent net renaming at {x}.{pin}")
        if a.startswith("DFF"):
            if x in ffs or y in ffs.values():
                raise ValueError("Duplicate DFF name")
            ffs[x] = y
    return ffs


def names(module, cells):
    drivers = {}
    for name, cell in module["cells"].items():
        if cell["type"].startswith("$_DFF_"):
            bit, = cell["connections"]["Q"]
            if bit in drivers:
                raise ValueError(f"Duplicate Q driver on {bit}")
            drivers[bit] = cells[name]
    if len(drivers) != len(cells) or len(cells) != 885:
        raise ValueError("Expected one mapped DFF per default NIM state bit")
    pairs = {}
    for bus, width in [("buf_data", 128), ("buf_target_cycle", 16), ("buf_valid", 1)]:
        bits = module["netnames"][bus]["bits"]
        if len(bits) != 4 * width:
            raise ValueError(f"Unexpected deskew geometry for {bus}")
        for index, bit in enumerate(bits):
            # Slang stores [0:3] unpacked arrays with slot 3 at the
            # low end. The packed valid vector is declared [3:0].
            slot, lane = divmod(index, width)
            suffix = f"[{slot}]" if width == 1 else f"[{3-slot}][{lane}]"
            pairs[f"{bus}_reg{suffix}"] = drivers[bit]
    if len(pairs) != 580 or len(set(pairs.values())) != 580:
        raise ValueError("Missing or ambiguous deskew flops")
    return pairs


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pre", type=Path)
    parser.add_argument("long", type=Path)
    parser.add_argument("short", type=Path)
    args = parser.parse_args()
    top = json.loads(args.pre.read_text())["modules"]["groq_nim_realsync"]
    for ref, impl in names(top, aliases(args.long, args.short)).items():
        print("set_user_match -type cell [format {%s/" + ref + "} $ref_path] $impl_path/" + impl + "/q_int_reg")
