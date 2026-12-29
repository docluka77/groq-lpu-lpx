"""Cross-check LPU clock groups and final gate replays, independent of slack."""
import json
from pathlib import Path
import re
import subprocess
import sys

from native_bank_grt import file_hash, require
from native_memory_clocks import trace


def report(base, route, gate, mode):
    flow = Path(__file__).resolve().parent
    data = json.loads((route/"route.json").read_text())
    old = json.loads((base/"route.json").read_text())
    hashes = data["sha256"]
    for key in ("global.odb", "global.sdc"):
        require(file_hash(base/key) == hashes["base/"+key] == old["sha256"][key], key)
    for key in ("global.odb", "global.sdc", "groq_native_lmem_mapped.v",
                "eco.tcl", "metrics.tcl", "routed_netlist.v", "openroad.log",
                "limits.rpt", "setup_coverage.rpt"):
        require(file_hash(route/key) == hashes[key], key)
    require(hashes["eco.tcl"] == file_hash(flow/("native_lmem_"+mode+".tcl")), mode)
    require(hashes["groq_native_lmem_mapped.v"] == old["sha256"]["groq_native_lmem_mapped.v"], "logic")
    require(data["period_ns"] == 2 and data["macros"] == 16 and data["top"] == "groq_native_lmem", "shape")
    log = (route/"openroad.log").read_text()
    if mode == "group":
        require("MEM_READ_SINKS 1144 via 88 groups" in log, "grouping")
    elif mode == "east":
        from native_lmem_ports import check
        data["port_check"] = check(base,route)
        require(log.count("READ_PORT ") == 32 and "READ_BUFFERS_REMOVED 63" in log,"read buffers")
    else:
        require(log.count("REBRANCH ") == 2, "launch taps")
    subprocess.run(["sha256sum", "--quiet", "-c", "inputs.sha256"], check=True, cwd=gate)
    require(hashes["routed_netlist.v"] in (gate/"inputs.sha256").read_text(), "unrelated netlist")
    ties = json.loads((route/"ties.json").read_text())
    require(ties["unclassified"] == 0 and ties["low_pins"] == 64 and
            ties["routed_sha256"] == hashes["routed_netlist.v"], "tie coverage")
    good = (gate/"sim.log").read_text()
    bad = (gate/"negative.log").read_text()
    cc = (gate/"compile.log").read_text()
    require("LMEM_PASS words=4096 bits=524288 secded=144" in good and
            not re.search(r"Fatal:|Error-|timing violation",good,re.I), "positive")
    require(bad.count("Fatal:") == 1 and "Data mismatch row=0 " in bad and
            "LMEM_PASS" not in bad, "corruption not caught")
    require("X-2025.06-SP1_Full64" in cc, "VCS version")
    data["clock_paths"] = trace((route/"routed_netlist.v").read_text(),1889,16)
    data["tie_audit"] = ties
    data["gate"] = dict(vcs="X-2025.06-SP1_Full64",sdf=False,words=4096,bits=524288,
                        secded=144,flip_detected=True,flip_row=0,warnings=cc.count("Warning-["),
                        logs={f:file_hash(gate/f) for f in ["compile.log","sim.log","negative.log"]})
    return data


if __name__ == "__main__":
    print(json.dumps(report(*map(Path, sys.argv[1:4]),sys.argv[4]), indent=2))
