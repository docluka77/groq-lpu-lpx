"""Bind the archived hierarchical proofs to one DC export, without adding proof counts."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re

from native_bank_receipt import digest, require

DOC = Path(__file__).resolve().parents[2]/"docs"
TOP = "groq_native_cluster"
MATRIX = "groq_linear32_P_PROGRAM1"
LINK = "groq_native_lpu_link"
MACRO = "fakeram7_2048x39"


def receipt(name):
    return json.loads((DOC/("native_"+name+".json")).read_text())


def view(blocks, start, stop, roots):
    live = Counter({start: 1})
    for b in reversed(blocks):
        k = b["design"]
        if live[k] and k not in stop:
            for name, count in b["references"].items():
                live[name] += count*live[k]
    require(set(live) == {n for n in live if n in roots or n == MACRO}, "unknown design")
    return live


def check_fm(folder, count, hashes=None):
    if hashes:
        for name, h in hashes.items():
            require(digest(folder/name) == h, "report mismatch "+name)
    log = (folder/"fm.log").read_text()
    require(re.findall(r"^Verification (\w+)", log, re.M) == ["SUCCEEDED"] and
            not re.search(r"^Error:|Only a subset", log, re.M), folder.name)
    require(re.findall(r"^ +(\d+) Passing compare points", log, re.M) == [str(count)],
            "point count "+folder.name)
    require("No unmatched points." in (folder/"unmatched.rpt").read_text().splitlines(),
            "unmatched "+folder.name)
    return dict(passing=count, log_sha256=digest(folder/"fm.log"))


def check(p):
    dc = receipt("dc_reassembled")
    meta = json.loads(p.assembly.read_text())
    blocks = meta["blocks"]
    root = {b["design"]: b for b in blocks}
    require(len(root) == len(blocks) == 43 and blocks[-1]["design"] == TOP, "hierarchy")
    require(meta["netlist_sha256"] == dc["netlist_sha256"], "DC drift")
    leaves = receipt("leaf_lec")["designs"]
    stages = [p.partitions/name/"verilog" for name in p.stages]
    raw = {}
    for name, b in root.items():
        path, = [d/(name+".v") for d in stages if (d/(name+".v")).is_file()]
        raw[name] = path.read_bytes()
        require(sha256(raw[name]).hexdigest() == b["gate_sha256"], "gate "+name)
    def rebuild(live, stop=()):
        h = sha256()
        for name, data in raw.items():
            if not live[name]:
                continue
            if name in stop:
                hdr = data[data.index(b"module "+name.encode()+b" ("):].split(b"\n  wire ", 1)[0]
                require(hdr.strip().endswith(b";") and b"endmodule" not in hdr and
                        b"assign" not in hdr, "nonempty stub")
                data = hdr+b"\nendmodule\n"
            h.update(data)
            h.update(b"\n")
        return h.hexdigest()
    def reach(name, stop=()):
        return view(blocks, name, stop, root)
    complete = reach(TOP)
    require(complete == Counter(meta["expanded_instances"]) == Counter(dc["expanded_instances"])
            and rebuild(complete) == dc["netlist_sha256"], "full gate hierarchy")
    stop = set(leaves) | {MATRIX}
    outer = reach(TOP, stop)
    shell = reach(MATRIX, {LINK})
    lpu = reach(LINK)
    require([outer[MACRO], shell[MACRO], lpu[MACRO]] == [656, 32, 32] and
            [outer[MATRIX], shell[LINK]] == [1, 8], "boundary multiplicities")
    composition = outer + shell + Counter({n:8*v for n,v in lpu.items()})
    composition.subtract({MATRIX:1, LINK:8})
    require(composition == complete and complete[MACRO] == 944, "composition")
    a, b, c = (receipt(n) for n in ("arithmetic_fm","matrix_lec","lpu_guided"))
    require(rebuild(outer, stop) == a["sha256"]["outer.v"] and
            rebuild(shell, {LINK}) == b["sha256"]["sub.v"] and
            rebuild(lpu) == c["input_sha256"]["sub.v"] and
            rebuild(reach(MATRIX)) == dc["matrix_netlist_sha256"] == b["matrix_dc_sha256"],
            "proof netlist differs from reassembled gates")
    require(a["outer_proven"] and a["unmatched_compare_points"] == 0 and
            b["unmatched_compare"] == [0,0] and c["unmatched_compare_points"] == 0,
            "incomplete proof")
    proofs = {TOP: check_fm(p.outer, 93933, a["sha256"]),
              MATRIX: check_fm(p.matrix, 46333, b["sha256"]),
              LINK: check_fm(p.lpu, 51183, c["report_sha256"])}
    require(digest(p.lpu/"sub.v") == rebuild(lpu), "LPU gates")
    for n, data in leaves.items():
        require(root[n]["gate_sha256"] == data["gate_sha256"] and not root[n]["references"]
                and data["instances"] == outer[n] and not data["unmatched_compare"]
                and not data["instantiated_black_boxes"], "leaf "+n)
        folder = (p.sxm if n.startswith("groq_sxm_slice") else p.leaves)/n
        hashes = [s.split(None,1) for s in (folder/"inputs.sha256").read_text().splitlines()]
        require([h for h,f in hashes if Path(f).name == n+".v"] == [data["gate_sha256"]], n)
        proofs[n] = check_fm(folder, data["passing"])
    require(len(proofs)==10 and sum(outer[n] for n in leaves)==112, "leaf coverage")
    return dict(scope="Hierarchical RTL to class.db, archived snapshots, SRAM contracts",
                dc_sha256=dc["netlist_sha256"], partitions=len(root), definitions=meta["definitions"],
                proof_boundaries=proofs, logic_leaf_instances=112, lpu_instances=8,
                macro_instances=dict(outer=656, matrix=32, links=8*32, total=944),
                flat_proof=False, macro_internals=False, asap7_gate_proof=False)


if __name__ == "__main__":
    arg = argparse.ArgumentParser(description=__doc__)
    for name in ("assembly","partitions","outer","matrix","lpu","leaves","sxm"):
        arg.add_argument(name, type=Path)
    arg.add_argument("stages",nargs="+")
    print(json.dumps(check(arg.parse_args()), indent=2))
