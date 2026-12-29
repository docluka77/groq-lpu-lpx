"""Audit the exact one-pin ECO on the checked routed parent and composed gates."""
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import require


def check(src, out):
    before = b"clkbuf_0_clk_regs (.A(clk_regs),"
    after = b"clkbuf_0_clk_regs (.A(net25239),"
    data = json.loads((out / "parent.json").read_text())
    old = {}
    for name in ["routed_netlist.v", "composed.v"]:
        a = (src / name).read_bytes()
        b = (out / name).read_bytes()
        require(a.count(before) == 1 and a.replace(before, after) == b, "unexpected ECO delta " + name)
        require(sha256(b).hexdigest() == data["sha256"][name], "stale export " + name)
        old[name] = sha256(a).hexdigest()
    require((out / "simulation_mode.txt").read_text().strip() == "default", "wrong delay mode")
    compile_log = (out / "compile.log").read_text()
    pos = (out / "sim.log").read_text()
    neg = (out / "negative.log").read_text()
    require("X-2025.06-SP1_Full64" in pos and pos.count(
        "IMEM_GATE_PASS rows=32768 slots=262144 delays=15 stalls=128") == 1, "incomplete replay")
    require(not re.search(r"^(?:Fatal:|Error|Warning:|warning:|Assertion .*failed)|timing violation",
                          pos, re.M), "unexpected replay event")
    require(neg.count("Fatal:") == 1 and neg.count("IMEM mismatch row=0 slot=0") == 1
            and "IMEM_GATE_PASS" not in neg, "bad fault control")
    data["original_route_sha256"] = old
    data["gate"] = dict(vcs="X-2025.06-SP1", delay="default", sdf=False, rows=32768,
                        slots=262144, delays=15, stalls=128, flipped_write_rejected=True,
                        warnings=sorted(re.findall(r"^Warning-\[(.*?)\]", compile_log, re.M)))
    return data


if __name__ == "__main__":
    print(json.dumps(check(*map(Path, sys.argv[1:])), indent=2))
