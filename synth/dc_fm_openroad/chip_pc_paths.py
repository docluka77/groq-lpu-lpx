"""Attribute routed setup summary rows to PC register bits in a flat LPX mapping."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re


def pc_registers(mapped):
    bits, drivers = {}, {}
    for row in mapped.read_bytes().split(b";"):
        if b".Y(\\gen_superlane[0].pc_sl [" in row:
            [bit] = re.findall(rb"\.pc_sl \[(\d+)\]", row)
            [n] = re.findall(rb"\.A\(([^)]+)\)", row)
            if n in bits or not row.lstrip().startswith(b"INV"):
                raise ValueError("Unexpected PC polarity or duplicate signal")
            bits[n] = int(bit)
        if row.lstrip().startswith(b"DFF"):
            [qn] = re.findall(rb"\.QN\(([^)]+)\)", row)
            if qn in drivers:
                raise ValueError("Duplicate QN")
            drivers[qn] = row.split()[1].decode()
    if len(bits) != 128 or set(bits.values()) != set(range(128)):
        raise ValueError("Expected eight 16-bit PC buses")
    return {drivers[n]: bit for n, bit in bits.items()}


def counts(mapped, directory):
    pc = pc_registers(mapped)
    ref = json.loads((directory / "metrics.json").read_text())
    data = {}
    for corner in ("tt", "ss"):
        count = Counter()
        path = directory / (corner + "_max_nonpositive.rpt")
        for line in path.read_text().splitlines():
            if not line.strip() or line.lstrip().startswith(("Startpoint", "---", "No paths found.")):
                continue
            src, _, dst, _, slack = line.split()
            if float(slack) > 0:
                raise ValueError("Unexpected positive slack")
            count[src.split("/")[0]] += 1
        if sum(count.values()) != ref["nonpositive_path_counts"][corner + "_max"]:
            raise ValueError("Incomplete path summary")
        rows = [dict(instance=k, bit=pc[k], endpoints=v) for k, v in count.most_common() if k in pc]
        data[corner] = dict(pc_launch=sum(x["endpoints"] for x in rows), breakdown=rows)
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mapped", type=Path)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    print(json.dumps(counts(args.mapped, args.directory), indent=2))
