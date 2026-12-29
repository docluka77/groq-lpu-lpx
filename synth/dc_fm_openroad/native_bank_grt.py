"""Record a native ASAP7 GRT run. Preserve negative slack and coverage warnings."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re

from native_bank_receipt import require, single

COUNTS = {"groq_native_slot": 64, "groq_native_params": 80, "groq_native_imem": 512, "groq_native_kv": 64, "groq_native_cluster": 944,
          "groq_native_kernel": 4, "groq_native_lmem": 16, "groq_native_lmem7w": 16}


def file_hash(path):
    h = sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1048576), b""):
            h.update(block)
    return h.hexdigest()


def verify_ties(root, coverage):
    """Resolve every bit against the physical TIELO pin and expected macro lane."""
    netlist = (root/"routed_netlist.v").read_text()
    require(not re.search(r"\b(?:zero_|one_)\b",netlist), "unmaterialized literal")
    low = re.findall(r"^\s*TIELOx1_ASAP7_75t_R\s+\S+\s+\(\.L\((\w+)\)\);",netlist,re.M)
    require(len(low)==len(set(low))==560, "expected 560 distinct physical ties")
    instances = re.findall(r"^\s*fakeram7_2048x39\s+\\(\S+)\s+\((.*?)\);",netlist,re.M|re.S)
    require(len(instances)==80, "wrong routed macro count")
    expected = {f"replica[{i}].bank.hard.depth[0].width[0].ram":32 for i in range(16)}
    expected.update({f"stripe[{i}].bank.hard.depth[{d}].width[{w}].ram":11 if w==3 else 39
                     for i in range(8) for d in range(2) for w in range(4)})
    if (root/"extraction.json").exists():
        info = json.loads((root/"extraction.json").read_text())
        require(info["macros"]==80 and
                info["sha256"]==file_hash(root/"groq_native_params_mapped.v"), "different CFG gates")
        expected = {k.replace(".bank.hard.",".bank/hard."):v for k,v in expected.items()}
    used = set()
    pins = set()
    for name, body in instances:
        live = expected.pop(name)
        data = single(r"\.wd_in\(\{([^}]+)\}\)",body).split(",")
        require(len(data)==39, "expected 39 SRAM input pins")
        for index, signal in enumerate(reversed(data)):
            signal = signal.strip()
            if index < live:
                require(signal not in low, "unexpected constant on active lane")
                continue
            require(signal in low and signal not in used, "missing or reused TIELO")
            used.add(signal)
            pins.add(f"{name}/wd_in[{index}]")
    require(not expected and set(low)==used, "unaccounted macro or constant")
    if coverage:
        require(coverage[0]=="Warning: There are 560 unconstrained endpoints." and
                len(coverage)==561 and pins=={line.strip() for line in coverage[1:]},
                "unclassified endpoints in check_setup")
    return {"constant_padding_inputs":len(pins),"direct_tielo_drivers":len(used),
            "unconstrained_reported":len(coverage[1:]),"other_unconstrained":0}


def mapped_sram_count(path, top, leaf="fakeram7_2048x39"):
    """Count expanded instances in Yosys write_verilog -noattr output.

    This deliberately accepts only the unparameterized mapped module and
    instance headers produced by this flow. Each child instance contributes
    its own macro count even when several instances share a definition.
    """
    from collections import Counter
    mod = re.compile(r"^module (\\\S+|[\w$]+)\s*\(")
    inst = re.compile(r"^  (\\\S+|[\w$]+) +(\\\S+|[\w$]+) +\(")
    defs = {}
    current = None
    with path.open() as stream:
        for line in stream:
            if line.startswith("module "):
                match = mod.match(line)
                require(current is None and match, "malformed mapped module")
                current = match[1]
                require(current not in defs, "repeated module "+current)
                defs[current] = Counter()
            elif line.startswith("endmodule"):
                require(current is not None, "unexpected endmodule")
                current = None
            elif line.startswith("  ") and line[2:3] != " ":
                if line.startswith(("  wire ", "  input ", "  output ", "  assign ", "  inout ", "  );", "  /*")):
                    continue
                match = inst.match(line)
                require(current and match, "unexpected mapped construct "+line[:100])
                defs[current][match[1]] += 1
    require(current is None and top in defs, "missing top or incomplete module")
    seen = {}
    active = set()

    def count(name):
        if name in seen:
            return seen[name]
        require(name not in active, "hierarchy cycle "+name)
        active.add(name)
        total = 0
        for child, n in defs[name].items():
            if child == leaf:
                total += n
            elif child in defs:
                total += n * count(child)
            else:
                require(child.endswith("_ASAP7_75t_R"), "unknown leaf "+child)
        active.remove(name)
        seen[name] = total
        return total

    total = count(top)
    require(seen.keys() == defs.keys(), "unreachable mapped module")
    return total


def record(root, platform, *, slot_parent=False):
    text = (root/"openroad.log").read_text()
    # GRT can report zero overflow yet skip a pin when the minimum layer
    # excludes its access track. The subsequent RC and slew are incomplete.
    require("[WARNING GRT-0026]" not in text and "Missing route to pin" not in text,
            "missing pin route in "+str(root))
    top = single(r"^OPENROAD_DONE top=(\w+) tech=asap7$", text)
    n, w, h = single(r"^ASAP7_SRAM_FLOORPLAN macros=(\d+) die_w=([.\d]+) die_h=([.\d]+)$", text)
    if slot_parent:
        require(top == "groq_native_imem" and int(n) == 8, "IMEM slot loss")
        design, leaf = root/"parent.v", "groq_native_slot"
    else:
        require(int(n) == COUNTS[top], "SRAM instance loss")
        design, leaf = root/(top+"_mapped.v"), "fakeram7_2048x39"
    require(mapped_sram_count(design, top, leaf) == int(n), "mapped macro count differs from floorplan")
    require(not re.search(r"^\[ERROR",text,re.M), "OpenROAD error")
    report = text.split("=== OR_METRICS_BEGIN ")[1].split("=== OR_METRICS_END")[0]
    corners = {}
    for corner in ("tt","ss"):
        part = report.split("--- Corner "+corner.upper()+" (")[1].split("--- Corner")[0]
        slacks = re.findall(r"^\s*([\d.-]+)\s+slack \((MET|VIOLATED)\)",part,re.M)
        require(len(slacks) == 2, "missing timing path")
        for (slack, status), delay, name in zip(slacks, ("max","min"), ("setup","hold")):
            count = int(single(rf"^ASAP7_NONPOSITIVE corner={corner} delay={delay} count=(\d+) group_limit=100000$",text))
            require((float(slack) >= 0) == (status=="MET") or float(slack)==0, "invalid timing result")
            require((root/f"{corner}_{delay}.rpt").stat().st_size > 0, "missing check report")
            corners[corner+"_"+name] = dict(slack_ps=float(slack),status=status,nonpositive_paths=count)
    electrical = {"max slew": 0, "max capacitance": 0}
    group = None
    for line in (root/"limits.rpt").read_text().splitlines():
        if line.strip().startswith("max "):
            group = line.strip()
        if "(VIOLATED)" in line:
            electrical[group] += 1
    coverage = (root/"setup_coverage.rpt").read_text().strip().splitlines()
    overflow = list(map(int,single(r"^Total\s+.*?%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$",text)))
    lib = platform/"lib_unpacked"
    a,b = [lib/("fakeram7_2048x39"+suffix+".lib") for suffix in ("","_ss")]
    require(b.exists(), "missing SS view")
    require(a.read_bytes().splitlines()[1:]==b.read_bytes().splitlines()[1:], "reassess SRAM corners")
    hashes = {}
    for path in [a,b,platform/"lef/fakeram7_2048x39.lef",design,root/"global.sdc",root/"global.odb",root/"openroad.log"]:
        require(path.stat().st_size>0, str(path))
        hashes[path.name] = file_hash(path)
    if (root/"base.sha256").is_file():
        for line in (root/"base.sha256").read_text().splitlines():
            value, filename = line.split(maxsplit=1)
            require(file_hash(Path(filename)) == value, "checkpoint drift")
            # A reroute consumes and produces global.odb and global.sdc.
            # Preserve the final digests under their literal file names.
            name = Path(filename).name
            if name in hashes and hashes[name] != value:
                name = "base/" + name
            require(name not in hashes or hashes[name] == value, "conflicting checkpoint names")
            hashes[name] = value
    for filename in ("routed_netlist.v","setup_coverage.rpt","limits.rpt"):
        hashes[filename] = file_hash(root/filename)
    ties = verify_ties(root, coverage) if top=="groq_native_params" else None
    return dict(top=top, tie_audit=ties, backend=single(r"^OpenROAD (\S+)",text),
                period_ns=float(single(r"^.*period_ns=([\d.]+) ===", report)),
                stage="global routing with estimated parasitics",
                checkpoint=single(r"^NATIVE_CHECKPOINT (.+)",text) if "NATIVE_CHECKPOINT " in text else None,
                sram_timing="same TT table for both standard cell corners",
                macros=int(n), die_um=[round(float(w),3),round(float(h),3)],overflow=overflow,
                wirelength_um=int(single(r"Total wirelength: (\d+) um",text)),
                warnings={code:text.count("[WARNING "+code+"]")
                          for code in sorted(set(re.findall(r"^\[WARNING ([^\]]+)\]",text,re.M)))},
                paths=corners, electrical=electrical, coverage_lines=len(coverage),
                coverage_head=coverage[:3], sha256=hashes)


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run",type=Path)
    parser.add_argument("platform",type=Path)
    args=parser.parse_args()
    print(json.dumps(record(args.run,args.platform),indent=2,allow_nan=False))
