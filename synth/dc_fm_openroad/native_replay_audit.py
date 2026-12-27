"""Check model selection, test outcomes and static-tool logs for the banked replay."""
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import digest, require, single, versions

sys.path.insert(0, str(Path(__file__).resolve().parents[2]/"uvm_tb/vcs/native_layer"))
from receipt import receipt


def audit(run, model, lint, slang):
    top = run/"native_layer"
    verified = receipt(top)
    log = (top/"compile.log").read_text()
    command = log.splitlines()[0]
    require("+define+SYNTH_ASAP7_SRAM" in command and str(model.resolve()) in command,
            "missing ASAP7 model")
    require("uvm-1.2" in command and "-top tb_native_layer" in command, "wrong top")
    require(not re.search(r"^(?:Warning|Error|Fatal)[-:]",log,re.M), "compiler diagnostics")
    require("fakeram7_2048x39" in log and "groq_native_rows" in log, "missing hierarchy")
    require(not re.search(r"^%(Warning|Error)",lint,re.M) and "Verilator: Built from" in lint,
            "missing clean Verilator run")
    require("Build succeeded: 0 errors, 0 warnings" in slang, "slang diagnostics")
    for case in top.glob("*_full_test_*/sim.log"):
        require(not re.search(r"warning: ce_in=1|^Error[-:]",case.read_text(),re.M),
                f"invalid address/control seen by SRAM in {case.parent.name}")
    total = sum(t.get("exact_values",0) for t in verified["tests"].values())
    require(total==374592, "numerical trace length")
    yosys, = set(re.findall(r"^ *Yosys ([0-9.]+\+[0-9]+) \(git sha1 [^\n]+\)$",slang,re.M))
    return dict(vcs=versions(log),uvm="1.2",top="groq_native_cluster",
                verilator=single(r"^- V e r i l a t i o n .*?(Verilator [0-9.]+ devel rev [^\n]+)$",lint),
                yosys=yosys,
                sram_sha256=digest(model),physical_image_sha256=verified["image_sha256"]["banked.hex"],
                exact_fixed_point_values=total,
                tests={k:v["verdict"] for k,v in verified["tests"].items()})


if __name__ == "__main__":
    run, model, lint, slang = map(Path,sys.argv[1:])
    print(json.dumps(audit(run,model,lint.read_text(),slang.read_text()),indent=2))
