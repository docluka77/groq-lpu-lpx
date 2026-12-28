"""Repeat a fixed IMEM/FIFO query on the next bank-address ECO."""
import argparse
import json
import re
from pathlib import Path

from check_chip_groups import read_points
from chip_imem_compare import CORNERS, SIDES, compare, digest, run, verify
from group_chip_slacks import require


def repeat(before, after, out):
    src = before / "after"
    verify(src)
    ref = json.loads((before / "result.json").read_text())
    receipt = json.loads((after / "trees/bypass.json").read_text())
    require(ref["after"]["reports_sha256"] == digest(src / "reports.sha256") and
            ref["after"]["map_sha256"] == receipt["input_sha256"] ==
            (src / "inputs.sha256").read_text().split()[0], "Wrong starting point")
    require((src / "map.sdc").read_bytes() == (after / "groups/map.sdc").read_bytes(), "SDC changed")
    rows = {}
    calls = (src / "targets.tcl").read_text().splitlines()
    pins = ref["launch"]
    for c in CORNERS:
        for name, (pin, _) in pins.items():
            require(calls.count(f"fifo_paths {c} {pin[:-3]} {c}_{name}") == 1, "Wrong launch")
        for side in SIDES:
            key = c + "_" + side
            match, = [m for line in calls if (m := re.fullmatch(
                rf"row_path {c} {pins['row'][0][:-3]} (_\d+_/D) {key}\.rpt", line))]
            rows[key] = dict(end=match[1])
    out.mkdir()
    new, tables = run(after, out / "after", pins, rows)
    require(new["map_sha256"] == receipt["mapped_sha256"], "Map digest mismatch")
    changes = {}
    for key, points in tables.items():
        table = src / (key + "_endpoints.rpt")
        require(digest(table) == ref["after"][key]["table_sha256"], "Wrong launch table")
        with table.open() as stream:
            changes[key] = compare(read_points(stream), points)
    result = dict(launch=pins, targets=rows, before=ref["after"], after=new, changes=changes,
                  prior_sha256=digest(before / "result.json"))
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("before", "after", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    result = repeat(*(p.resolve() for p in (args.before, args.after, args.out)))
    print("BANK_LAUNCH_PASS", result["changes"])
