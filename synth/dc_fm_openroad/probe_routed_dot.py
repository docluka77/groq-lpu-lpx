"""Fixed-source diagnostic inside a routed OpenROAD chip, before the watch."""
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from probe_dot_dma import LABELS, parse, registers, require, targets, tcl


def emit(mapped, folder):
    digest = sha256(mapped.read_bytes()).hexdigest()
    selection = targets(registers(mapped, digest))
    folder.mkdir()
    (folder / "selection.json").write_text(json.dumps(
        dict(mapped_sha256=digest, targets=selection), indent=2))
    body = tcl(selection)
    require(body.endswith("exit\n"), "probe no longer terminates")
    (folder / "probe.tcl").write_text(body[:-5])


def collect(metrics, folder):
    report = json.loads(metrics.read_text())
    result = json.loads((folder / "selection.json").read_text())
    selected = result["targets"]
    for c in ("tt", "ss"):
        row = {k: parse((folder / f"{c}_{k}.rpt").read_text(), c) for k in ("core", *LABELS)}
        worst = report["paths"][c]["max"]["core"]
        require(all(worst[k] == v for k, v in row["core"].items()), "different routed core maximum")
        for label in LABELS:
            path = row[label]
            if label.startswith("fifo"):
                require(path["start"] in selected["ptr"], "unexpected FIFO start")
                continue
            require(path["end"] + "/D" in selected["sums"], "unexpected sum destination")
            if label == "skip":
                require(path["start"] in selected["skip"], "wrong skip register")
            else:
                require(re.fullmatch(r"dot_(act|wt)_" + label + r"_i\[\d+\]", path["start"]),
                        "wrong DOT input")
        result[c] = row
    (folder / "paths.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    {"emit": emit, "collect": collect}[sys.argv[1]](*map(Path, sys.argv[2:]))
