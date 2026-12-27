"""Validate against b13fb09 measurements after the independent PyTorch check."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from full_layer_vliw.receipt import collect, digest


def unpack_banks(image):
    """Recover the old checkpoint stream from physical bus writes, without the compiler."""
    if len(image) != 25601 or any(len(w) != 32 or not 0 <= int(w,16) < 2**128 for w in image):
        raise ValueError("malformed physical image")
    if any(int(w,16) for w in image[24152:24576]) or any(int(w,16) >> 32 for w in image[24576:]):
        raise ValueError("nonzero reserved bits")
    entries = [w[-8:] for w in image[24576:]] + ["00000000"]*3
    tables = ["".join(entries[i:i+4][::-1]) for i in range(0,1028,4)]
    words = []
    for layer in range(5):
        for base, count in [(0,2944),(14720,184),(15640,32),(15800,32)]:
            start = base + layer*count
            words.extend(image[start:start+count])
        words.extend(tables)
    return words + image[15960:24152]


def receipt(root):
    result = collect(root, "native_layer")
    physical = digest(root/"story"/"banked.hex")
    for prompt in ("story","alternate"):
        path = root/prompt/"banked.hex"
        if digest(path) != physical or unpack_banks(path.read_text().splitlines()) != (
                root/prompt/"parameters.hex").read_text().splitlines():
            raise ValueError(f"banked CFG reconstruction failed for {prompt}")
    result["image_sha256"]["banked.hex"] = physical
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
