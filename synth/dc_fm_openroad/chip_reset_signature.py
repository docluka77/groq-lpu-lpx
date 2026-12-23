"""Recover the non-inverting core reset signature from a flat LPX export."""
import argparse
from collections import defaultdict
from pathlib import Path
import re

from check_reset_tree import BUF, PIN, ROOT, compare


def signature(netlist):
    rows = [s.strip() for s in netlist.read_bytes().split(b";")]
    if rows[-1] != b"endmodule" or not rows[0].startswith(b"module groq_lpu_chip_top "):
        raise ValueError("Incomplete chip export")
    edges = defaultdict(list)
    drivers = []
    for row in rows:
        if b".Y(core_rst_n)" in row:
            drivers.append(row.split(None, 2)[:2])
        if row.startswith(b"BUFx"):
            match = BUF.fullmatch(row)
            if match:
                edges[match[2]].append(match[3])
    [(master, root)] = drivers
    if not re.fullmatch(rb"AO21x[12]_ASAP7_75t_R", master) or not re.fullmatch(rb"_\d+_", root):
        raise ValueError("Unexpected reset source " + repr(drivers))
    depth = {ROOT: 0}
    todo = [ROOT]
    while todo:
        n = todo.pop()
        for child in edges[n]:
            if child in depth:
                raise ValueError("Reset cycle or multiple drivers")
            depth[child] = depth[n] + 1
            todo.append(child)
    leaves = 0
    max_depth = 0
    for row in rows:
        if b"(" not in row or (row.startswith(b"BUFx") and BUF.fullmatch(row)):
            continue
        for pin, net in PIN.findall(row):
            if net in depth and pin != b"Y":
                leaves += 1
                max_depth = max(max_depth, depth[net])
    if not (60000 <= leaves <= 68000 and 0 < max_depth <= 256):
        raise ValueError("Unexpected reset topology " + str((leaves, max_depth)))
    return dict(rst_driver=root.decode(), rst_master=master.decode(), rst_leaves=leaves,
                rst_old_buffers=len(depth)-1, rst_old_depth=max_depth)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", nargs="?", type=Path)
    args = parser.parse_args()
    sig = signature(args.before)
    if args.after:
        driver = "{rst_master} {rst_driver} ".format(**sig).encode()
        compare(args.before, args.after, driver, sig["rst_leaves"], sig["rst_old_buffers"])
    else:
        for k, v in sig.items():
            print("set", k, v)
