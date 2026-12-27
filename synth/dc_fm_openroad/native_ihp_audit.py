"""Prove which IHP functional models ran and compare with the banked layer record."""
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import digest, require, single, versions

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "uvm_tb/vcs/native_layer"))
from receipt import receipt


def audit(run, views):
    top = run / "native_layer"
    log = (top / "compile.log").read_text()
    command = log.splitlines()[0].split()
    models = ["core_behavioral", "2048x64_c2", "4096x8_c3"]
    paths = [views / f"RM_IHPSG13_1P_{name}_bm_bist.v" for name in models]
    args = ["+define+FUNCTIONAL", "+define+GROQ_NATIVE_IHP", "+define+SYNTH_SG13_SRAM",
            "uvm-1.2", "tb_native_layer"] + [str(path.resolve()) for path in paths]
    require(all(arg in command for arg in args) and "+define+SYNTH_ASAP7_SRAM" not in command,
            "wrong macro profile")
    require(not re.search(r"^(?:Warning|Error|Fatal)[-:]", log, re.M), "compiler diagnostics")
    counts = {}
    for seed in range(9710, 9715):
        case, = top.glob(f"*_full_test_{seed}/sim.log")
        text = case.read_text()
        data, ecc = single(r"^NATIVE_IHP_MODELS data=(\d+) ecc=(\d+)$", text)
        require((data, ecc) == ("616", "160"), "incomplete binding")
        require(not re.search(r"^(?:Warning|Error|Fatal)[-:]", text, re.M), "model diagnostics")
        counts[str(seed)] = {"data": int(data), "ecc": int(ecc)}
    result = receipt(top)
    require(result == json.loads((REPO / "docs/native_layer_measured.json").read_text()),
            "trace, images, schedule, outcome or version changed")
    tests = result["tests"]
    total = sum(test.get("exact_values", 0) for test in tests.values())
    require(total == 374592, "numerical trace length")
    return dict(top="groq_native_cluster", vcs=versions(log), uvm="1.2",
                profile="IHP SG13G2 functional SRAM models",
                model_sha256={p.name: digest(p) for p in paths},
                macro_instances_by_seed=counts, image_sha256=result["image_sha256"],
                exact_fixed_point_values=total, tests={k:v["verdict"] for k,v in tests.items()},
                trace_sha256={k:v["trace_sha256"] for k,v in tests.items() if v["verdict"] == "PASS"})


if __name__ == "__main__":
    print(json.dumps(audit(*map(Path, sys.argv[1:])), indent=2, allow_nan=False))
