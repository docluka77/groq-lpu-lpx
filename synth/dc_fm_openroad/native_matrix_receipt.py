"""Audit native matrix storage timing coverage and functional gate replay."""
from collections import Counter
import json
from pathlib import Path
import re
import sys

from native_bank_grt import file_hash, record, require, single
from native_matrix_storage import paths, TYPES


def pin_check(text, coverage, part):
    kernel = part == "kernel"
    if kernel:
        names = {f"hard.depth[0].width[{w}].ram" for w in range(4)}
        pins = {f"hard.depth[0].width[3].ram/wd_in[{b}]" for b in range(27, 39)}
    else:
        names = {f"gen_banks[{bank}].gen_sub_macro[{stripe}].u_sram_macro/gen_asap7_word.u_asap7_ram_{side}"
                 for bank in range(4) for stripe in range(2) for side in ("hi", "lo")}
        pins = {name+"/addr_in[10]" for name in names}
        pins.update(f"{name}/wd_in[{b}]" for name in names if name.endswith("_hi") for b in range(33,39))
        drivers = re.findall(r"\.Y\(ecc_syndrome\[(\d+)\]\)", text)
        require(sorted(map(int, drivers)) == list(range(16)), "syndrome driver loss")
    require(coverage[0] == f"Warning: There are {len(pins)} unconstrained endpoints."
            and Counter(s.strip() for s in coverage[1:]) == Counter(pins), "unclassified endpoints")
    low = Counter(re.findall(r"^\s*TIELOx1_ASAP7_75t_R\s+\S+\s+\(\.L\((\S+)\)\);", text, re.M))
    instances = re.findall(r"^\s*fakeram7_2048x39\s+\\(\S+)\s+\((.*?)\);", text, re.M | re.S)
    require(Counter(n for n, _ in instances) == Counter(names), "macro loss")
    ties = set()
    for name, body in instances:
        for port, width in (("addr_in", 11), ("wd_in", 39)):
            data = single(r"\."+port+r"\(\{([^}]+)\}\)", body).split(",")
            require(len(data)==width, "incomplete "+port)
            for bit, wire in enumerate(reversed(data)):
                key = f"{name}/{port}[{bit}]"
                net = wire.strip()
                if key in pins:
                    require(low[net] == 1 and net not in ties, "expected distinct TIELO "+key)
                    ties.add(net)
                else:
                    require(net and not low[net], "constant on live pin "+key)
    require(len(ties)==len(pins), "pin coverage")
    return dict(unconstrained=len(pins), confirmed_ground=len(ties), other_unconstrained=0,
                address_padding=0 if kernel else 16, data_padding=12 if kernel else 48)


def receipt(src, sim, platform):
    part = src.name[len("native_"):]
    kernel = part == "kernel"
    extracted = json.loads((src/"extraction.json").read_text())
    require(set(extracted["paths"]) == paths()[part] and len(extracted["paths"]) == len(paths()[part])
            and extracted["source_top"] == TYPES[part][0], "extraction mismatch")
    route = record(src, platform)
    require(route == json.loads((src/"route.json").read_text()) and
            extracted["top"] == route["top"] and extracted["macros"] == route["macros"] and
            extracted["sha256"] == route["sha256"][route["top"]+"_mapped.v"], "wrong route")
    pins = pin_check((src/"routed_netlist.v").read_text(),
                     (src/"setup_coverage.rpt").read_text().splitlines(), part)
    log = (src/"openroad.log").read_text()
    route["hold_margin_ps"] = float(single(r"^ASAP7 hold repair margin ([.\d]+) ps", log))
    route["hold_buffers"] = int(single(r"Inserted (\d+) hold buffers\.", log))
    route["clock_sinks"] = int(single(r'Clock net "clk" has (\d+) sinks', log))
    tag = "KERNEL_PASS words=2048 bits=294912" if kernel else "LMEM_PASS words=4096 bits=524288 secded=144"
    inputs = {}
    for line in (sim/"inputs.sha256").read_text().splitlines():
        checksum, name = line.split(maxsplit=1)
        f = Path(name)
        require(file_hash(f) == checksum and f.name not in inputs, "simulation input drift")
        inputs[f.name] = checksum
    for name in ("route.json", "routed_netlist.v"):
        require(inputs[name] == file_hash(src/name), "wrong simulation route")
    passed, failed = [(sim/f).read_text() for f in ("sim.log", "negative.log")]
    require(passed.splitlines().count(tag) == 1 and not re.search(
        r"^(Fatal:|Error-|Error:|Assertion .*failed)|timing violation", passed, re.I | re.M), "gate replay")
    require(failed.count("Fatal:") == 1 and "Data mismatch row=0 " in failed and tag not in failed,
            "negative control")
    compile_log = (sim/"compile.log").read_text()
    warnings = Counter(re.findall(r"^Warning-\[([^]]+)\]", compile_log, re.M))
    require(sum(warnings.values()) == len(re.findall("^Warning", compile_log, re.M)), "unclassified warning")
    version = single(r"Compiler version (\S+); Runtime version", passed)
    gate = dict(version=version, sdf=False, positive=tag, flipped_write_detected=True,
                compile_warnings=warnings, inputs=inputs,
                logs={f:file_hash(sim/f) for f in ("sim.log", "negative.log", "compile.log")})
    return dict(extraction=extracted, route=route, pins=pins, vcs=gate)


if __name__ == "__main__":
    print(json.dumps(receipt(*map(Path, sys.argv[1:])), indent=2, allow_nan=False))
