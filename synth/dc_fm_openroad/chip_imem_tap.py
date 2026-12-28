"""Keep the IMEM decode root load fixed by taking a tap one level up."""
import argparse
import json
from pathlib import Path

from check_chip_trees import BUFFER, check as collapse
from chip_bank_select import CELL, PIN
from chip_imem_grant import generate
from group_chip_slacks import require
from insert_chip_trees import insert


def tap_edit(mapped, info):
    decode = [x for x in info["direct"] if ".slice_vliw_valid_o " not in x["root"]]
    require(len(decode) == 1 and len(info["direct"]) == 2 and decode[0]["depth"] == 2,
            "Expected one two-level decode and one valid load")
    item = decode[0]
    leaf = item["leaf"].encode()
    parent = {dst: src for _, _, src, dst in BUFFER.findall(mapped)}
    require(leaf in parent and parent.get(parent[leaf]) == item["root"].encode(),
            "Wrong buffer chain")
    inst, port = item["sink"].encode().split(b"/")
    edits = [(*pin.span(2), parent[leaf]) for cell in CELL.finditer(mapped) if cell[2] == inst
             for pin in PIN.finditer(mapped, cell.start(3), cell.end(3))
             if pin[1] == port and pin[2] == leaf]
    require(len(edits) == 1, "Unresolved decode pin")
    return edits, dict(item, tap=parent[leaf].decode())


def generate_tap(raw, source, directed, out):
    selection = out.parent / "both_pins"
    generate(raw, source, directed, selection)
    info = json.loads((selection / "bypass.json").read_text())
    original, mapped = raw.read_bytes(), source.read_bytes()
    old = collapse(original, mapped)
    require(old["sha256_after"] == info["input_sha256"] and old["sha256_before"] == info["reference_sha256"],
            "Selection inputs changed")
    edits, tap = tap_edit(mapped, info)
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(original, path.read_bytes())
    require(new["outputs"] == old["outputs"] and new["buffers"] == old["buffers"],
            "Unexpected fanout change")
    info.update(remaining_buffered_pins=new["outputs"], direct=[], tap=tap, mapped_sha256=new["sha256_after"])
    (out / "bypass.json").write_text(json.dumps(info, indent=2) + "\n")
    print("IMEM_DECODE_TAP", tap["sink"], tap["tap"], new["sha256_after"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("raw", "source", "directed", "out"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    generate_tap(args.raw, args.source, args.directed, args.out)
