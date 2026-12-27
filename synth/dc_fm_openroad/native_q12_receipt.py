"""Collect a complete DC + Formality result from one or more native Q12 runs."""
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

FLOW = Path(__file__).resolve().parent
REPO = FLOW.parents[1]
TOPS = {
    "groq_vxm_q12_lane", "groq_q12_exp", "groq_q12_div", "groq_q12_root",
    "groq_sxm_slice", "groq_icu_slice", "groq_head_reduce", "groq_retire_port",
    "groq_mem_slice",
}
SUFFIX = {"groq_sxm_slice": "_P_ELEM_BITS32_P_STREAM_WIDTH512",
          "groq_mem_slice": "_BANK_ADDR_W7_BANK_DEPTH128"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def capture(pattern, text):
    matches = re.findall(pattern, text, re.M)
    require(len(matches) == 1, f"wanted one {pattern!r}, found {len(matches)}")
    return matches[0]


def warnings(text):
    counts = Counter()
    for line in text.splitlines():
        if line.lstrip().startswith("Warning:"):
            code = re.search(r"\(([A-Z_]+-\d+)\)\s*$", line)
            counts[code[1] if code else "uncoded"] += 1
    return dict(sorted(counts.items()))


def digest(path):
    h = sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def check_hashes(root):
    top = root.name
    rtl = ["rtl/groq_pkg.sv", f"rtl/{top}.sv"]
    if top == "groq_mem_slice":
        rtl = [f"sram_ip/groq_{name}.sv" for name in
               ("sram_macro_sp", "sram_ecc_secded", "mem_agu", "mem_slice")]
    artifacts = [FLOW / "dc_synth.tcl", FLOW / "fm_equiv.tcl",
                 root / "dc" / f"{top}_dc.v", root / "dc" / f"{top}.svf"]
    records = (root / "inputs.sha256").read_text().splitlines()
    require(len(records) == len(rtl) + len(artifacts), f"{top}: incomplete hashes")
    hashes = {}
    for line, path in zip(records, [Path(f) for f in rtl] + artifacts):
        expected, name = line.split("  ", 1)
        require(Path(name) == path, f"{top}: unexpected input {name}")
        source = root / path
        require(source.stat().st_size and digest(source) == expected, f"changed: {source}")
        if not path.is_absolute():
            require(digest(REPO / path) == expected, f"checkout differs: {path}")
        hashes[path.name] = expected
    return hashes


def check_undriven(root, fm):
    """Audit FM-399 at the DW module boundary in this DC netlist format.

    Accept only omitted named outputs or individual SYNOPSYS_UNCONNECTED
    wires with exactly one pin and no other use in the parent module.
    Fail on unknown syntax or shared wires instead of guessing.
    """
    logs = (root / "fmwork/formality.log").read_text()
    entries = [line for line in logs.splitlines() if "is undriven." in line]
    counts = re.findall(r"Warning: (\d+) \((\d+)\) undriven nets .* \(FM-399\)", fm)
    expected = [("0", str(len(entries)))] if entries else []
    require(counts == expected, f"{root.name}: missing FM-399 details")
    if not entries:
        return {}
    names = {}
    for line in entries:
        entry = re.fullmatch(r"Info: +Net i:/WORK/(\w+_DW\w+)/(\w+)(?:\[(\d+)\])? is undriven\.", line)
        require(entry is not None, f"not an implementation DW port: {line}")
        child, port, bit = entry.groups()
        pin = (port, None if bit is None else int(bit))
        pins = names.setdefault(child, set())
        require(pin not in pins, f"duplicate {line}")
        pins.add(pin)
    text = (root / "dc" / f"{root.name}_dc.v").read_text()
    modules = dict(re.findall(r"^module +(\w+) +(.*?)^endmodule\b", text, re.M | re.S))
    instances = {name: [] for name in names}
    orphans = {}
    for parent, body in modules.items():
        if "_DW" not in body:
            continue
        orphans[parent] = Counter(re.findall(r"\bSYNOPSYS_UNCONNECTED_\d+\b", body))
        for match in re.finditer(r"^ +(\w+_DW\w+) +\S+ +\(([^;]*)\)\s*;", body, re.M):
            child, args = match.groups()
            if child in names:
                instances[child].append((parent, args))
    result = Counter()
    for child, pins in names.items():
        require(child in modules and instances[child], f"unresolved child {child}")
        for port, bit in sorted(pins):
            where = f"{child}.{port}[{bit}]"
            bounds = "" if bit is None else r"\[(\d+):0\]\s*"
            output = re.search(r"\boutput\s+" + bounds + r"(?:\w+\s*,\s*)*" + port +
                               r"(?:\s*,\s*\w+)*\s*;", modules[child])
            require(output, f"unexpected output declaration: {where}")
            for parent, args in instances[child]:
                require(args.lstrip().startswith("."), f"unnamed ports: {parent}")
                conn = re.findall(r"\." + port + r"\s*\(([^()]*)\)", args)
                if not conn:
                    require(not re.search(r"\." + port + r"\b", args), f"unknown connection: {where}")
                    result["omitted"] += 1
                    continue
                require(len(conn) == 1, f"multiple connections: {where}")
                signal = conn[0].strip()
                if bit is not None:
                    require(signal.startswith("{") and signal.endswith("}"), f"not a concat: {where}")
                    parts = []
                    for item in map(str.strip, signal[1:-1].split(",")):
                        span = re.fullmatch(r"(\w+)\[(\d+):(\d+)\]", item)
                        if span:
                            msb, lsb = int(span[2]), int(span[3])
                            step = 1 if msb < lsb else -1
                            parts.extend(f"{span[1]}[{i}]" for i in range(msb, lsb+step, step))
                        else:
                            require(re.fullmatch(r"\w+(?:\[\d+\])?", item), f"bad pin: {where}")
                            parts.append(item)
                    require(len(parts) == int(output[1]) + 1, f"width mismatch: {where}")
                    signal = parts[-1-bit]
                require(re.fullmatch(r"SYNOPSYS_UNCONNECTED_\d+", signal) and
                        orphans[parent][signal] == 2 and
                        re.search(r"\bwire\b[^;]*\b" + signal + r"\b", modules[parent]),
                        f"{where} reaches {parent}.{signal}")
                result["unused_wire"] += 1
    return {"nets": len(entries), **dict(sorted(result.items()))}


def collect_block(root):
    top = root.name
    ref = top + SUFFIX.get(top, "")
    dc = (root / "dc.log").read_text()
    fm = (root / "fm.log").read_text()
    qor = (root / "dc/qor.rpt").read_text()
    lint = (root / "dc/check_design.rpt").read_text()
    unmatched = (root / "fm/unmatched.rpt").read_text()
    failures = (root / "fm/failing.rpt").read_text()
    require(not re.search(r"^\s*Error:", dc + fm + lint, re.M), f"{top}: error in logs")
    require(f"DC_SYNTH_DONE top={top}" in dc.splitlines() and
            re.search(r"Loading db file '.*/class\.db'", dc), f"{top}: DC did not map")
    require(f"FM_EQUIV_PASS top={top} mode=dc_db" in fm.splitlines() and
            "Verification SUCCEEDED" in fm.splitlines(), f"{top}: no proof")
    require(capture(r"^Reference\s+: r:/WORK/(\S+)", unmatched) == ref and
            capture(r"^Implementation\s+: i:/WORK/(\S+)", unmatched) == top,
            f"{top}: wrong reference configuration")
    require("No unmatched points." in unmatched and "No failing compare points." in failures,
            f"{top}: incomplete proof")
    require("0(0) Unmatched reference(implementation) compare points" in fm,
            f"{top}: missing match summary")
    passed = int(capture(r"^ *(\d+) Passing compare points", fm))
    row = [int(n) for n in capture(r"^Passing \(equivalent\) +([0-9 ]+)", fm).split()]
    require(len(row) == 8 and not any(row[:4]) and sum(row[4:7]) == row[7] == passed > 0,
            f"{top}: unexpected cut/black box or mismatched count")
    failed = capture(r"^Failing \(not equivalent\) +([0-9 ]+)", fm)
    require([int(n) for n in failed.split()] == [0]*8, f"{top}: failing points")
    require(float(capture(r"Critical Path Clk Period: *([\d.]+)", qor)) == 100.0,
            f"{top}: unexpected constraint")
    version = r"^ *Version (\S+) for linux64 "
    return {
        "reference": ref, "dc": capture(version, dc), "fm": capture(version, fm),
        "passing": passed, "failing": 0, "unmatched": 0,
        "ports": row[4], "dffs": row[5], "latches": row[6],
        "leaf_cells": int(capture(r"Leaf Cell Count: *(\d+)", qor)),
        "dc_warnings": warnings(dc), "pre_map_check_design": warnings(lint),
        "fm_warnings": warnings(fm), "sha256": check_hashes(root),
        "undriven_output_audit": check_undriven(root, fm),
    }


def collect(roots):
    results = {}
    for path in roots:
        root = Path(path).resolve()
        # Allow individual proof directories when only one RTL block
        # changed. Still require a successful, nonduplicated parent status.
        selected = None
        if (root / "inputs.sha256").is_file():
            selected, root = root.name, root.parent
        rows = (root / "status").read_text().splitlines()
        seen = set()
        for line in rows:
            top, rc = line.split()
            require(top in TOPS and top not in seen and rc == "0", f"bad batch row: {line}")
            seen.add(top)
            if selected is None or top == selected:
                require(top not in results, f"duplicate proof: {top}")
                results[top] = collect_block(root / top)
        require(selected is None or selected in seen, f"missing batch row: {selected}")
    require(set(results) == TOPS, f"missing: {sorted(TOPS - results.keys())}")
    return {"library": "class.db", "period_ns": 100, "design_rule_fixing": False,
            "passing": sum(v["passing"] for v in results.values()),
            "blocks": dict(sorted(results.items()))}


if __name__ == "__main__":
    print(json.dumps(collect(sys.argv[1:]), indent=2))
