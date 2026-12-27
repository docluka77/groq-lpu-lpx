"""Emit the portable numerical/transport receipt from an already checked VCS build."""
import csv
from hashlib import sha256
import json
from pathlib import Path
import re
import sys


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def collect(root, suite="full_layer_vliw"):
    cases = json.loads((root / "comparison.json").read_text())
    with (root.parent / "results.tsv").open() as stream:
        rows = [row for row in csv.DictReader(stream, delimiter="\t") if row["suite"] == suite]
    expected = {"9710": "PASS", "9711": "PASS", "9712": "PASS",
                "9713": "EXPECTED_FAIL", "9714": "EXPECTED_FAIL"}
    if len(rows) != 5 or {row["seed"]: row["verdict"] for row in rows} != expected:
        raise ValueError("incomplete full-layer regression")
    versions = re.findall(r"Version (\S+_Full64)", (root / "compile.log").read_text())
    if not versions:
        raise ValueError("missing VCS version")
    tests = {}
    for row in rows:
        seed = row["seed"]
        case, = root.glob(f"*_full_test_{seed}")
        log = (case / "sim.log").read_text()
        entry = {"verdict": row["verdict"]}
        if row["verdict"] == "PASS":
            counts, = re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\] ([^\n]+)", log, re.M)
            entry["counts"] = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", counts)}
            checked = cases[seed]
            if digest(case / "trace.txt") != checked["trace_sha256"]:
                raise ValueError("trace changed since comparison")
            entry.update(checked)
        else:
            tag = {"9713": "KV_HISTORY", "9714": "NO_DENOM"}[seed]
            if not re.search(r"^UVM_FATAL .*\[" + tag + r"\]", log, re.M):
                raise ValueError("unexpected fault")
            entry["fatal"] = tag
        tests[seed] = entry
    if tests["9710"]["layers"] != tests["9711"]["layers"]:
        raise ValueError("split metrics mismatch")
    # Keep the exact hash for each trace. Ordering differs for the split run.
    del tests["9711"]["layers"]
    tests["9711"]["same_layer_metrics_as"] = "9710"
    images = {name: digest(root / "story" / name) for name in
              ["parameters.hex", "linear.hex", "full.hex", "prefix.hex", "append.hex"]}
    if any(digest(root / "alternate" / name) != value for name, value in images.items()):
        raise ValueError("weights or program depend on test prompt")
    return {"model": "Stories260K", "vcs": versions[0], "image_sha256": images, "tests": tests}


if __name__ == "__main__":
    print(json.dumps(collect(Path(sys.argv[1])), indent=2, allow_nan=False))
