"""Validate against b13fb09 measurements after the independent PyTorch check."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from full_layer_vliw.receipt import collect


def receipt(root):
    result = collect(root, "native_layer")
    previous = Path(__file__).resolve().parents[3] / "docs/full_layer_measured.json"
    base = json.loads(previous.read_text())
    for name in ("parameters.hex", "linear.hex"):
        if result["image_sha256"][name] != base["image_sha256"][name]:
            raise AssertionError(f"base image changed: {name}")
    for seed in ("9710", "9711", "9712"):
        test = result["tests"][seed]
        if test["trace_sha256"] != base["tests"][seed]["trace_sha256"] or test["exact_values"] != 124864:
            raise AssertionError(f"trace drift for {seed}")
        counts = test["counts"]
        if counts["kv_reads"] != 5440 or counts["kv_writes"] != 320 or counts["commit"] != counts["issue"]:
            raise AssertionError(f"unexpected transactions for {seed}")
        # The numerical tables are unchanged. Keep one canonical copy.
        if test.pop("layers", None) != base["tests"][seed].get("layers"):
            raise AssertionError(f"FP32 metric drift for {seed}")
    result["numeric_baseline"] = "b13fb09"
    result["program_rows_and_writes"] = json.loads((root/"story"/"programs.json").read_text())
    return result


if __name__ == "__main__":
    print(json.dumps(receipt(Path(sys.argv[1])), indent=2, allow_nan=False))
