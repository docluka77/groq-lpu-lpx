"""Try one direct QN-to-inverter load on the AXI FIFO read pointer.

Input is an audited run_row_grant_sta.sh directory for this exact map.
Leave all other loads on their existing trees. Re-run both STA corners,
structural recovery and buffer equivalence before accepting any candidate.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess

from chip_critical_bypass import edits_for_paths
from check_chip_trees import check as collapse
from group_chip_slacks import registers, require
from insert_chip_trees import SYNC_RESETS, bank_roots, insert

POINTER = re.compile(r"u_axis_bridge\.gen_async_cdc\.u_cdc_fifo\.rd_bin_(?:next|q) *\[2\]$")
FIRST_GATE = re.compile(rb" [\^v] (_\d+_)/(\w+) \((\w+)_ASAP7_75t_R\)")


def prefix(row, detail, corner, names):
    """Select only the first non-buffer fanout reached after the launching QN."""
    start = row["start"]
    label = names.get(start.split("/")[0], "")
    require(row["search"] == "fixed_launch" and row["corner"] == corner
            and row["launch"] == label and POINTER.search(label), "Wrong FIFO launch")
    require(row["detail_sha256"] == sha256(detail).hexdigest(), "Stale detail report")
    require(row["detail_slack_ps"] < 0, "No failing path at this corner")
    gates = list(FIRST_GATE.finditer(detail))
    require(len(gates) >= 3 and gates[0][2] == b"CLK" and gates[1][2] == b"QN"
            and gates[0][1] == gates[1][1] and gates[1][1].decode() + "/QN" == start,
            "Unexpected source flop")
    gate = gates[2]
    require(gate[2] == b"A" and gate[3].startswith(b"INVx"), "First load is not an inverter")
    return detail[:gate.end()], gate[1].decode() + "/A"


def select(rows, details, names):
    reports, sinks = {}, set()
    for corner in ("tt", "ss"):
        row = rows[corner + "_from_fifo2"]
        reports[corner], pin = prefix(row, details[corner], corner, names)
        sinks.add((row["start"], pin, row["nets"][0]))
    require(len(sinks) == 1, "TT and SS do not select the same branch")
    return reports, sinks.pop()


def generate(raw, source, directed, out):
    for name in ("reports", "inputs", "selection"):
        subprocess.run(["sha256sum", "--quiet", "-c", name + ".sha256"], cwd=directed, check=True)
    expected = (directed / "inputs.sha256").read_text().split()[0]
    names = registers(source, expected)
    rows = json.loads((directed / "row_paths.json").read_text())
    details = {c: (directed / (c + "_from_fifo2.rpt")).read_bytes() for c in ("tt", "ss")}
    reports, (launch, sink, root) = select(rows, details, names)
    before, mapped = raw.read_bytes(), source.read_bytes()
    old = collapse(before, mapped)
    require(old["sha256_after"] == expected, "Map changed")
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
                   remaining_buffered_pins=new["outputs"], launch=launch, direct=pins)
    (out / "bypass.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print("FIFO_DIRECT_PIN", sink, new["sha256_after"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("raw", "source", "directed", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    generate(args.raw, args.source, args.directed, args.out)
