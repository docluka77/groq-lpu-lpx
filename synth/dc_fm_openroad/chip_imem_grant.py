"""Reconnect common instruction-valid loads on failing IMEM-to-DMA paths.

Use the six west, east and unnamed examples from run_row_grant_sta.sh.
Protect the row decoder itself and stop before KV and DMA arbitration.
A candidate must be retimed at both corners and checked against the raw map.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess

from check_chip_trees import check as collapse
from chip_critical_bypass import SINK, edits_for_paths
from group_chip_slacks import registers, require
from insert_chip_trees import SYNC_RESETS, bank_roots, insert

ROW = re.compile(r"u_imem\.gen_predecode\.gen_fetch\[(\d+)\]\.row_hit *\[(\d+)\]$")
NET = re.compile(rb"^[ \t]*([^\r\n]+?) \(net\)[ \t]*$", re.M)


def corridor(row, data, corner, side, names):
    """Require a timed memory write path, not a generic IMEM-to-VXM example."""
    require(row["corner"] == corner and row["detail_slack_ps"] < 0, "Not a failing path")
    require(sha256(data).hexdigest() == row["detail_sha256"], "Stale path report")
    src, dst = row["start"], row["end"]
    require(src.endswith("/QN") and dst.endswith("/D") and
            data.startswith(b"Startpoint: " + src[:-3].encode() + b" ") and
            b"\nEndpoint: " + dst[:-2].encode() + b" " in data, "Wrong path terminals")
    label = names.get(src[:-3], "")
    match = ROW.search(label)
    require(match and label == row["launch"], "Not an IMEM row launch")
    nets = list(NET.finditer(data))
    labels = [m[1].decode() for m in nets]
    require(labels == row["nets"], "Path labels differ")
    fetch, address = match.groups()
    row_net = f"u_imem.gen_predecode.gen_fetch[{fetch}].row_hit[{address}]"
    bundle = [i for i, n in enumerate(labels) if ".imem_vliw_bundle_i[" in n]
    valid = [i for i, n in enumerate(labels) if n.endswith(f".slice_vliw_valid_o[{fetch}]")]
    kv = [i for i, n in enumerate(labels) if n in ("kv_w_hit", "kv_e_hit")]
    writes = [i for i, n in enumerate(labels) if n in ("dma_mem_w_wr_en", "dma_mem_e_wr_en")]
    require(len(bundle) == len(valid) == len(kv) == len(writes) == 1 and row_net in labels
            and labels.index(row_net) < bundle[0] < valid[0] < kv[0] < writes[0],
            "No ordered row, instruction, valid, KV and DMA path")
    bank = labels[writes[0]].split("_")[2]
    require(side in (bank, "unnamed") and
            any(f".u_mem_{bank}." in n and ".bank_addr[" in n for n in labels[writes[0]+1:]),
            "Memory side or bank address mismatch")
    fragment = data[nets[bundle[0]].end():nets[kv[0]].start()]
    return {m.groups(): m[0] for m in SINK.finditer(fragment)}


def common(rows, reports, names):
    shared = None
    for corner in ("tt", "ss"):
        for side in ("w", "e", "unnamed"):
            key = f"{corner}_{side}"
            seen = corridor(rows[key], reports[key], corner, side, names)
            shared = seen if shared is None else {p: s for p, s in shared.items() if p in seen}
    require(shared, "No common buffered data input")
    return b"\n".join(shared.values())


def generate(raw, source, directed, out):
    for kind in ("reports", "inputs", "selection"):
        subprocess.run(["sha256sum", "--quiet", "-c", kind + ".sha256"], cwd=directed, check=True)
    target = (directed / "inputs.sha256").read_text().split()[0]
    names = registers(source, target)
    rows = json.loads((directed / "row_paths.json").read_text())
    reports = {key: (directed / (key + ".rpt")).read_bytes()
               for key in ("tt_w", "tt_e", "tt_unnamed", "ss_w", "ss_e", "ss_unnamed")}
    selected = common(rows, reports, names)
    original, mapped = raw.read_bytes(), source.read_bytes()
    old = collapse(original, mapped)
    require(old["sha256_after"] == target, "Input map changed")
    excluded = set(SYNC_RESETS) | set(bank_roots(original))
    edits, pins = edits_for_paths(mapped, {"tt": selected, "ss": selected}, excluded, 1)
    require(all(p["corners"] == ["ss", "tt"] for p in pins), "Single-corner pin")
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(original, path.read_bytes())
    require(new["outputs"] + len(pins) == old["outputs"] and new["buffers"] == old["buffers"],
            "Unexpected fanout change")
    result = dict(reference_sha256=old["sha256_before"], input_sha256=target,
                  mapped_sha256=new["sha256_after"], buffers=new["buffers"],
                  remaining_buffered_pins=new["outputs"], direct=pins,
                  reports={k: rows[k]["detail_sha256"] for k in sorted(reports)})
    (out / "bypass.json").write_text(json.dumps(result, indent=2) + "\n")
    print("IMEM_GRANT_PINS", len(pins), result["mapped_sha256"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("raw", "source", "directed", "out"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    generate(args.raw, args.source, args.directed, args.out)
