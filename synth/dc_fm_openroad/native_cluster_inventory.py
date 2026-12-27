"""Check every full-size storage placement in the post-slang hierarchy.

Run at the repository root with the native_cluster work directory and
(optionally) the original DC elaboration directory. This is a pre-map
audit. It cannot establish post-map retention or physical timing.
"""
from collections import Counter, defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import digest, require, single


def expected_instances():
    banks = {}
    def bank(owner, path, pages, columns):
        for d in range(pages):
            for w in range(columns):
                banks[f"{path}.hard.depth[{d}].width[{w}].ram"] = owner
    for i in range(8):
        bank("outer_imem", f"imem.banks[{i}].bank", 16, 4)
        bank("matrix_imem", f"mac.engine.compiled.kernel[{i}].bank", 1, 4)
        bank("cfg", f"params.stripe[{i}].bank", 2, 4)
    for i in range(16):
        bank("table", f"params.replica[{i}].bank", 1, 1)
    slices = {f"cache.stripe[{i}].mem": "kv" for i in range(4)}
    for i in range(8):
        for side in ("w", "e"):
            slices[f"mac.engine.cluster.gen_chip[{i}].u_lpu.u_mem_{side}"] = "lpu"
    for prefix, owner in slices.items():
        for i in range(4):
            for j in range(2):
                base = f"{prefix}.gen_banks[{i}].gen_sub_macro[{j}].u_sram_macro"
                for half in ("hi", "lo"):
                    banks[f"{base}.gen_asap7_word.u_asap7_ram_{half}"] = owner
    require(len(banks) == 944, "inventory definition drift")
    return banks


def inventory(root, dc=None):
    sources = {}
    for item in (root/"inputs.sha256").read_text().splitlines():
        value, name = item.split(maxsplit=1)
        require(digest(Path(name)) == value, "input drift: " + name)
        if name.endswith(".sv"):
            sources[name] = value
    spec = expected_instances()
    found = Counter()
    memories = defaultdict(Counter)
    modules = 0
    h = sha256()
    with (root/"initial.il").open("rb") as stream:
        for line in stream:
            h.update(line)
            if line.startswith(b"module "):
                modules += 1
                name, _, path = line.split()[1][1:].decode().partition("$groq_native_cluster.")
            elif line.startswith(b"  cell \\fakeram7_2048x39 "):
                pin = path + "." + line.split()[2][1:].decode()
                require(pin in spec, f"unexpected or repeated macro {pin}")
                found[spec.pop(pin)] += 1
            elif line.startswith(b"  memory "):
                width, size = single(r"^  memory width (\d+) size (\d+) ", line.decode())
                memories[name].update(arrays=1, bits=int(width)*int(size))
    require(not spec, "missing RAMs: " + str(list(spec)[:3]))
    stat = (root/"initial.stat").read_text().split("=== design hierarchy ===")[1]
    def number(field):
        return int(single(rf"^ +Number of {field}: +(\d+)$", stat))
    require(sum(found.values()) == int(single(r"^ +fakeram7_2048x39 +(\d+)$", stat)), "macro count drift")
    for key, field in [("arrays","memories"), ("bits","memory bits")]:
        require(sum(v[key] for v in memories.values()) == number(field), key)
    lines = []
    with (root/"yosys.log").open() as stream:
        for line in stream:
            if line.startswith("Warning:") or line.startswith("ERROR:"):
                raise ValueError(line)
            if line.startswith((" Yosys ", "Removed ", "Found and reported ", "6.5. Executing CHECK")):
                lines.append(line)
            if line.startswith("Found and reported "):
                break
    log = "".join(lines)
    require("6.5. Executing CHECK" in log and log.endswith("Found and reported 0 problems.\n"),
            "missing clean first synth check")
    info = dict(stage="full pre-map hierarchy", top="groq_native_cluster",
                yosys=single(r"^ Yosys (\S+)", log), definitions_including_ram=modules,
                sram_by_role=found, logical_arrays=memories,
                cells_before_clean=number("cells"), first_check_problems=0,
                initial_rtlil_sha256=h.hexdigest(), rtl_sha256=sources)
    if dc is not None:
        for path, value in sources.items():
            require(digest(dc/path) == value, "different DC source: " + path)
        text = (dc/"dc.log").read_text()
        require(int(single(r"^NATIVE_MACROS_PRE (\d+)$", text)) == 944, "DC macro count")
        full = (dc/"dc/check_design.rpt").read_text()
        report = full.split("Warning:")[0]
        bins = {k:int(v) for k,v in re.findall(r"\((LINT-\d+)\) +(\d+)", report)}
        n = int(single(r"^Information: There are (\d+) potential problems in your design\.", text))
        # LINT-55 is Information for the SRAM model. Count each
        # warning separately and cross-check the LINT-99 total.
        require(bins.pop("LINT-55") == 1 and
                "Information: Design 'fakeram7_2048x39' does not contain any cells or nets. (LINT-55)" in full,
                "unexpected black box")
        require(sum(bins.values()) == n == full.count("\nWarning:"), "check_design summary")
        info["dc"] = dict(version=single(r"^Version: +(\S+)", report), macros_pre=944,
                          check_design_warnings=bins, informational_black_boxes=1, potential_problems=n,
                          elaborated_ddc_sha256=digest(dc/"dc/elaborated.ddc"))
    return info


if __name__ == "__main__":
    print(json.dumps(inventory(*map(Path, sys.argv[1:])), indent=2, sort_keys=True))
