"""Try just the final shared valid-to-KV load, leaving decode fanout intact."""
from pathlib import Path
import json
import sys

from chip_imem_grant import generate
from check_chip_trees import check as collapse
from chip_bank_select import CELL, PIN
from group_chip_slacks import require
from insert_chip_trees import insert


def final_load(raw, source, full, out):
    # Start from the original F map. Use the full pass only for selection.
    info = json.loads((full / "bypass.json").read_text())
    entries = [x for x in info["direct"] if ".slice_vliw_valid_o " in x["root"]]
    require(len(entries) == 1 and len(info["direct"]) > 1, "Expected one final valid load and a decode load")
    item = entries[0]
    mapped = source.read_bytes()
    original = raw.read_bytes()
    old = collapse(original, mapped)
    require(old["sha256_after"] == info["input_sha256"] and old["sha256_before"] == info["reference_sha256"],
            "Mismatched valid-only input")
    inst, port = item["sink"].encode().split(b"/")
    edits = []
    for cell in CELL.finditer(mapped):
        if cell[2] == inst:
            for pin in PIN.finditer(mapped, cell.start(3), cell.end(3)):
                if pin[1] == port and pin[2] == item["leaf"].encode():
                    edits.append((*pin.span(2), item["root"].encode()))
    require(len(edits) == 1, "Unresolved valid input")
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(original, path.read_bytes())
    require(new["outputs"] + 1 == old["outputs"] and new["buffers"] == old["buffers"],
            "Unexpected fanout change")
    info.update(remaining_buffered_pins=new["outputs"], direct=entries, mapped_sha256=new["sha256_after"])
    (out / "bypass.json").write_text(json.dumps(info, indent=2) + "\n")
    print("IMEM_VALID_PIN", item["sink"], new["sha256_after"])


if __name__ == "__main__":
    raw, source, directed, out = map(Path, sys.argv[1:])
    baseline = out.parent / "both_pins"
    generate(raw, source, directed, baseline)
    final_load(raw, source, baseline, out)
