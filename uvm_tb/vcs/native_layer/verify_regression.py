"""Check a VCS replay against both accepted baselines and the pipeline contract.

Pass one run.py output directory, or several if suites ran in separate jobs.
All checks read the logs and traces on disk. No RTL or reference is executed.
"""
import csv
import json
from pathlib import Path
import re
import sys

from receipt import receipt as native_receipt
from full_layer_vliw.receipt import collect as legacy_receipt

DOC = Path(__file__).resolve().parents[3]/"docs"
LAYER = {"9710": "PASS", "9711": "PASS", "9712": "PASS",
         "9713": "EXPECTED_FAIL", "9714": "EXPECTED_FAIL"}
EXPECTED = {"native_layer": LAYER, "full_layer_vliw": LAYER,
            "linear_vliw": {"9700": "PASS", "9701": "EXPECTED_FAIL"},
            "q12_pipeline": {"9720": "PASS"}}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verify(paths):
    suites = {}
    for path in paths:
        with (path / "results.tsv").open() as stream:
            for row in csv.DictReader(stream, delimiter="\t"):
                suite = row["suite"]
                if suite not in EXPECTED:
                    continue
                root, outcomes = suites.setdefault(suite, (path/suite, {}))
                seed = row["seed"]
                require(root.parent == path and seed not in outcomes, f"duplicate {suite} {seed}")
                outcomes[seed] = row["verdict"]
    require({k: v[1] for k, v in suites.items()} == EXPECTED, "missing or failed VCS case")
    for name, (root, _) in suites.items():
        compile_log = (root/"compile.log").read_text()
        require("Version " in compile_log and not re.search(r"^(?:Warning|Error|Fatal)[-:]",
                                                            compile_log, re.M), f"{name} compile")
    for name, reader, reference in [
        ("native_layer", native_receipt, "native_layer_measured.json"),
        ("full_layer_vliw", legacy_receipt, "full_layer_measured.json"),
    ]:
        actual = reader(suites[name][0])
        require(actual == json.loads((DOC/reference).read_text()), f"measurement drift: {name}")
    for seed in ("9710", "9711", "9712"):
        raw = []
        for suite in ("native_layer", "full_layer_vliw"):
            trace, = suites[suite][0].glob(f"*_full_test_{seed}/trace.txt")
            raw.append(trace.read_bytes())
        require(raw[0] == raw[1] and len(raw[0].splitlines()) == 1856, f"trace drift: {seed}")
    for suite, seed, pattern in [
        ("linear_vliw", 9700, r"^UVM_INFO .*\[NEW_UVM_PASS\] dots=1024 issue=768 commit=768$"),
        ("linear_vliw", 9701, r"^UVM_FATAL .*\[TRANSPORT\] "),
        ("q12_pipeline", 9720, r"^UVM_INFO .*\[NEW_UVM_PASS\] accepted=3219 exception_flags=656$"),
    ]:
        log, = suites[suite][0].glob(f"*_{seed}/sim.log")
        require(len(re.findall(pattern, log.read_text(), re.M)) == 1, f"scoreboard: {seed}")
    print("PASS: 4 suites, 8 positive + 5 named negative cases")
    print("Native and legacy each match 374592 integer values, 3 byte-identical traces")


if __name__ == "__main__":
    verify([Path(arg).resolve() for arg in sys.argv[1:]])
