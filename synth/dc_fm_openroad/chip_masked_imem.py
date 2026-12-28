"""Measure IMEM launches masked by the FIFO in global setup summaries."""
import argparse
import json
from pathlib import Path
import re

from chip_imem_compare import CORNERS, SIDES, compare, digest, run, verify
from group_chip_slacks import require


def select(rows):
    pins, targets = {}, {}
    for suffix, key, pattern in (
            ("unnamed", "row", r"u_imem\.gen_predecode\.gen_fetch\[1\]\.row_hit *\[2\]$"),
            ("fifo_any", "winner", r"u_cdc_fifo\.rd_bin_(?:next|q) *\[0\]$"),
            ("from_fifo2", "fifo2", r"u_cdc_fifo\.rd_bin_(?:next|q) *\[2\]$")):
        unique = {(rows[c + "_" + suffix]["start"], rows[c + "_" + suffix]["launch"]) for c in CORNERS}
        require(len(unique) == 1, "Corner mismatch")
        pin, label = unique.pop()
        require(re.fullmatch(r"_\d+_/QN", pin) and re.search(pattern, label), "Unexpected launch")
        pins[key] = pin, label
    for c in CORNERS:
        for side in SIDES:
            row = rows[c + "_fifo_" + side]
            require((row["start"], row["launch"]) == pins["winner"] and row["corner"] == c,
                    "Wrong competing path")
            require(row["capture"] == "unknown" if side == "unnamed" else
                    ".u_mem_" + side + "." in row["capture"] and "bank_rdata" in row["capture"],
                    "Wrong memory side")
            targets[c + "_" + side] = dict(end=row["end"])
    return pins, targets


def measure(before, after, directed, out):
    verify(directed)
    rows = json.loads((directed / "row_paths.json").read_text())
    pins, targets = select(rows)
    receipt = json.loads((after / "trees/bypass.json").read_text())
    require((directed / "inputs.sha256").read_text().split()[0] == receipt["input_sha256"]
            and receipt["launch"] == pins["winner"][0], "Wrong source or pre-ECO map")
    require((before / "groups/map.sdc").read_bytes() == (after / "groups/map.sdc").read_bytes()
            == (directed / "map.sdc").read_bytes(), "SDC changed")
    out.mkdir()
    a, old = run(before, out / "before", pins, targets)
    b, new = run(after, out / "after", pins, targets)
    require(a["map_sha256"] == receipt["input_sha256"] and b["map_sha256"] == receipt["mapped_sha256"],
            "Mismatched maps")
    paths = {}
    for c in CORNERS:
        for side in SIDES:
            key = c + "_" + side
            end = targets[key]["end"]
            require(abs(old[c + "_winner"][end][1] - rows[c + "_fifo_" + side]["detail_slack_ps"]) < .02,
                    "Competing launch did not reproduce")
            for variant in ("before", "after"):
                report = out / variant / (key + ".rpt")
                nets = re.findall(r"^[ \t]*([^\r\n]+?) \(net\)[ \t]*$", report.read_text(), re.M)
                paths[variant + "_" + key] = dict(report_sha256=digest(report),
                    labels=[n for n in nets if any(x in n for x in
                        ("row_hit", "imem_vliw_bundle", "slice_vliw_valid", "kv_", "dma_mem", "bank_addr"))])
    result = dict(launch=pins, targets=targets, paths=paths, before=a, after=b,
                  changes={k: compare(old[k], new[k]) for k in old})
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("before", "after", "directed", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    result = measure(*(p.resolve() for p in (args.before, args.after, args.directed, args.out)))
    print("MASKED_LAUNCH_PASS", result["changes"])
