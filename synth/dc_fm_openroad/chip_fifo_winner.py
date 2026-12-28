"""Bypass the inverter load on the FIFO launch winning both setup searches."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess

from chip_critical_bypass import edits_for_paths
from chip_fifo_bypass import FIRST_GATE
from check_chip_trees import check as collapse
from group_chip_slacks import registers, require
from insert_chip_trees import SYNC_RESETS, bank_roots, insert


def prefix(row, detail, corner, names):
    pin = row["start"]
    label = names.get(pin.split("/")[0], "")
    require("search" not in row and row["corner"] == corner and row["launch"] == label and
            re.search(r"u_axis_bridge\.gen_async_cdc\.u_cdc_fifo\.rd_bin_(?:q|next) *\[\d+\]$", label),
            "Expected a FIFO winner")
    require(row["detail_slack_ps"] < 0 and row["detail_sha256"] == sha256(detail).hexdigest(),
            "Stale or clean report")
    gates = list(FIRST_GATE.finditer(detail))
    require(len(gates) >= 3 and gates[0][2] == b"CLK" and gates[1][2] == b"QN"
            and gates[0][1] == gates[1][1] and gates[1][1].decode() + "/QN" == pin,
            "Unexpected source flop")
    load = gates[2]
    require(load[2] == b"A" and load[3].startswith(b"INVx"), "Expected inverter")
    return detail[:load.end()], (pin, load[1].decode() + "/A", row["nets"][0])


def select(rows, details, names):
    reports, loads = {}, set()
    for c in ("tt", "ss"):
        reports[c], load = prefix(rows[c + "_fifo_any"], details[c], c, names)
        loads.add(load)
    require(len(loads) == 1, "Different TT/SS winners")
    return reports, loads.pop()


def generate(raw, source, directed, out):
    for name in ("reports", "inputs", "selection"):
        subprocess.run(["sha256sum", "--quiet", "-c", name + ".sha256"], cwd=directed, check=True)
    expected = (directed / "inputs.sha256").read_text().split()[0]
    names = registers(source, expected)
    rows = json.loads((directed / "row_paths.json").read_text())
    details = {c: (directed / (c + "_fifo_any.rpt")).read_bytes() for c in ("tt", "ss")}
    reports, (launch, sink, root) = select(rows, details, names)
    before, mapped = raw.read_bytes(), source.read_bytes()
    old = collapse(before, mapped)
    require(old["sha256_after"] == expected, "Input map changed")
    protected = set(SYNC_RESETS) | set(bank_roots(before))
    edits, pins = edits_for_paths(mapped, reports, protected, 1)
    require(len(edits) == len(pins) == 1 and pins[0]["sink"] == sink and pins[0]["root"] == root
            and pins[0]["corners"] == ["ss", "tt"], "Not one common pointer load")
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(before, path.read_bytes())
    require(new["outputs"] + 1 == old["outputs"] and new["buffers"] == old["buffers"],
            "Unexpected fanout change")
    receipt = dict(reference_sha256=old["sha256_before"], input_sha256=expected,
                   mapped_sha256=new["sha256_after"], buffers=new["buffers"],
                   remaining_buffered_pins=new["outputs"], launch=launch,
                   label=names[launch.split("/")[0]], direct=pins)
    (out / "bypass.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print("FIFO_WINNER_PIN", sink, new["sha256_after"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("raw", "source", "directed", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    generate(args.raw, args.source, args.directed, args.out)
