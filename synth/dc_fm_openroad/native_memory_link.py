"""Separate source analysis from elaboration/link and check every reported open load."""
import json
from collections import Counter
from pathlib import Path
import re
import sys

from native_bank_grt import file_hash, require


def check(root, pdk, net):
    docs = Path(__file__).resolve().parents[2]/"docs"
    expected = json.loads((docs/"native_memory_bind.json").read_text())
    digest = file_hash(net)
    counts = Counter(groq_native_kv=80, groq_native_slot=3, groq_native_imem=40,
                     groq_native_lmem=102, groq_native_params=3)
    if digest != expected["netlist_sha256"]:
        expected = json.loads((docs/"native_cluster_rebind.json").read_text())
        counts["groq_native_rows$groq_native_cluster.a_rows[0].block_rf"] = 400
    if digest != expected["netlist_sha256"]:
        narrowed = json.loads((docs/"native_lpu_ports.json").read_text())
        require(narrowed["source_sha256"] == expected["netlist_sha256"], "stale parent")
        expected = dict(narrowed, models_sha256=expected["models_sha256"])
    require(digest == expected["netlist_sha256"], "wrong composition")
    for name, sha in expected["models_sha256"].items():
        base = pdk/"verilog" if name.startswith("fakeram") else pdk/"verilog/stdcell"
        require(file_hash(base/name) == sha, "changed model "+name)
    log = (root/"link.log").read_text()
    require((root/"simv_bound").stat().st_size > 0 and "../simv_bound up to date" in log,
            "incomplete binary")
    require(re.search(r'^Top Level Modules:\s+groq_native_cluster\s+TimeScale', log, re.M),
            "wrong top")
    require(not re.search(r"^(Error-|Error:|Fatal:)", log, re.M), "compiler error")
    models = pdk/"verilog/stdcell"
    inv = models/"asap7sc7p5t_INVBUF_RVT_TT_201020.v"
    require("Version X-2025.06-SP1_Full64" in log, "VCS build drift")
    v = inv.read_text()
    loads = re.findall(r'^Warning-\[TFIPC\].*\n.*\n(\S+), "(\w+) (clkload\d+)\( \.A \((\S+)\)\);"',
                       log, re.M)
    require(len(loads) == len(set(loads)) == log.count("Warning-[") == sum(counts.values())
            and Counter(k for k, _, _, _ in loads) == counts,
            "unclassified port warning")
    for name in {key for _, key, _, _ in loads}:
        model, = re.findall(r"module "+re.escape(name)+r" \(Y, A\);(.*?)endmodule", v, re.S)
        require("output Y;" in model and "input A;" in model, "unclassified cell "+name)
    times, = re.findall(r"CPU time: ([\d.]+) seconds to compile \+ ([\d.]+) seconds to elab \+ ([\d.]+) seconds to link", log)
    return dict(top="groq_native_cluster", vcs="X-2025.06-SP1_Full64", netlist_sha256=expected["netlist_sha256"],
                phases=["compile", "elaborate", "link"], cpu_seconds=list(map(float, times)),
                tfipc_open_y=Counter(k for k, _, _, _ in loads),
                notices=re.findall(r"^Notice: (.*)$", log, re.M),
                functional_simulation=False, sdf=False)


if __name__ == "__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
