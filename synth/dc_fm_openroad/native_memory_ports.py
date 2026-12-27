"""Extract the actual logical port counts of the three native program/data arrays."""
from hashlib import sha256
import json
from pathlib import Path
import sys

ARRAYS = {
    ("groq_native_cluster", "cfg"),
    ("groq_native_imem", "image"),
    ("groq_matvec_cluster", "compiled.code"),
}


def report(path):
    fields = {"SIZE", "WIDTH", "RD_PORTS", "WR_PORTS", "RD_CLK_ENABLE"}
    module = entry = None
    count = 0
    arrays = {}
    digest = sha256()
    with path.open("rb") as netlist:
        for raw in netlist:
            digest.update(raw)
            if raw.startswith(b"module "):
                module = raw.split()[1].decode().lstrip("\\").split("$")[0]
            if raw.startswith(b"  cell $mem_v2 "):
                count += 1
                name = raw.split()[2].decode().lstrip("\\")
                if (module, name) in ARRAYS:
                    entry = {}
            elif entry is not None and raw.startswith(b"    parameter "):
                _, key, value = raw.decode().split(maxsplit=2)
                key = key.lstrip("\\")
                if key in fields:
                    entry[key] = value.strip()
            elif entry is not None and raw.strip() == b"end":
                if set(entry) != fields or name in arrays:
                    raise ValueError(f"incomplete or duplicate array: {name}")
                clocks = entry.pop("RD_CLK_ENABLE").split("'")[-1]
                if len(clocks) != int(entry["RD_PORTS"]) or set(clocks) - set("01"):
                    raise ValueError(f"cannot decode clock enable: {name}")
                arrays[name] = {k.lower(): int(v) for k, v in entry.items()}
                arrays[name]["async_read_ports"] = clocks.count("0")
                entry = None
    if len(arrays) != len(ARRAYS) or entry is not None:
        raise ValueError("missing native array")
    return {"rtlil_sha256": digest.hexdigest(), "mem_v2_cells": count,
            "logical_arrays": arrays}


if __name__ == "__main__":
    print(json.dumps(report(Path(sys.argv[1])), indent=2, sort_keys=True))
