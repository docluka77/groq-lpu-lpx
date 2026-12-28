"""Use the other first-level decode buffer, preserving load on the PC branch."""
import argparse
import json
from pathlib import Path

from check_chip_trees import BUFFER, check as collapse
from chip_imem_grant import generate
from chip_imem_tap import tap_edit
from group_chip_slacks import require
from insert_chip_trees import insert


def sibling_edit(mapped, info):
    [(start, end, parent)], item = tap_edit(mapped, info)
    buffers = {dst: (master, src) for master, _, src, dst in BUFFER.findall(mapped)}
    matches = [dst for dst, entry in buffers.items() if dst != parent and entry == buffers[parent]]
    require(len(matches) == 1, "Need one matching sibling on this root")
    sibling, = matches
    def children(net):
        return sorted(master for master, src in buffers.values() if src == net)
    require(children(parent) and children(parent) == children(sibling), "Asymmetric decode branches")
    return [(start, end, sibling)], dict(item, parent=parent.decode(), tap=sibling.decode())


def generate_sibling(raw, source, directed, out):
    selection = out.parent / "both_pins"
    generate(raw, source, directed, selection)
    info = json.loads((selection / "bypass.json").read_text())
    original, mapped = raw.read_bytes(), source.read_bytes()
    old = collapse(original, mapped)
    require(old["sha256_after"] == info["input_sha256"] and old["sha256_before"] == info["reference_sha256"],
            "Selection inputs changed")
    edits, tap = sibling_edit(mapped, info)
    out.mkdir()
    path = out / "groq_lpu_chip_top_mapped.v"
    insert(mapped, path, edits)
    new = collapse(original, path.read_bytes())
    require(new["outputs"] == old["outputs"] and new["buffers"] == old["buffers"],
            "Unexpected fanout change")
    info.update(remaining_buffered_pins=new["outputs"], direct=[], tap=tap, mapped_sha256=new["sha256_after"])
    (out / "bypass.json").write_text(json.dumps(info, indent=2) + "\n")
    print("IMEM_SIBLING_TAP", tap["sink"], tap["tap"], new["sha256_after"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("raw", "source", "directed", "out"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    generate_sibling(args.raw, args.source, args.directed, args.out)
