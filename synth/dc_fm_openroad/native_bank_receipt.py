"""Validate results without distributing PDK files or proprietary tool logs."""
import hashlib
import json
from pathlib import Path
import re
import sys


def single(pattern, text):
    result, = re.findall(pattern, text, re.M)
    return result


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def fingerprints(path):
    pairs = [s.split(maxsplit=1) for s in path.read_text().splitlines()]
    for checksum, name in pairs:
        require(digest(path.parent / name) == checksum, f"input drift: {name}")
    return {Path(name).name: value for value, name in pairs}


def versions(text):
    return single(r"^\s*Version (X-\S+)", text)


def lec(root, name, count):
    dc = (root/"dc.log").read_text()
    fm = (root/"fm.log").read_text()
    require(not re.search(r"^Error:", dc + "\n" + fm, re.M), "DC or Formality diagnostics")
    for step in ("PRE", "POST"):
        require(int(single(r"^NATIVE_MACROS_" + step + r" (\d+)$", dc)) == count, "wrong macro count")
    require(f"DC_SYNTH_DONE top={name}\n" in dc and f"FM_EQUIV_PASS top={name}\n" in fm,
            "incomplete map or verify")
    require("\nVerification SUCCEEDED\n" in fm and "No unmatched points." in
            (root/"unmatched.rpt").read_text(), "incomplete equivalence")
    boxes = (root/"black_boxes.rpt").read_text()
    require("fakeram7_2048x39" in boxes and
            re.findall(r"Instances\s+:\s+(\d+) of (\d+)", boxes) == [(str(count),str(count))]*2,
            "unexpected black-box instances")
    sources = fingerprints(root/"inputs.sha256")
    return dict(top=name, dc=versions(dc), formality=versions(fm), library="class.db",
                fakeram7_2048x39=count, passing=int(single(r"^\s*(\d+) Passing compare points", fm)),
                unmatched=0, sha256={k:v for k,v in sources.items()
                                    if k.endswith((".sv",".v",".svf")) and k not in
                                    ("groq_switch_elastic.sv","groq_mxm_zero_select.sv")})


def collect(ram, params):
    proof = lec(params, "groq_native_params", 80)
    data = {}
    for mode in ("ihp","asap7"):
        root = ram/mode
        log = (root/"sim.log").read_text()
        compile_log = (root/"compile.log").read_text()
        require(not re.search(r"^(?:Warning|Error|Fatal)[-:]| ERROR: ", compile_log+"\n"+log, re.M|re.I),
                f"diagnostics: {mode}")
        counts = single(r"^BANK_PASS (.*)$", log)
        require(counts == "imem=32768 lines=3072 lut=16400 dma=17480", "incomplete SRAM sweep")
        sources = fingerprints(root/"sources.sha256")
        for file in ("groq_native_params.sv", "groq_banked_sram.sv"):
            require(proof["sha256"][file] == sources[file], "RTL drift")
        data[mode] = dict(vcs=versions(compile_log), sha256=sources,
                          reads={k:int(v) for k,v in (s.split("=") for s in counts.split())})
    return dict(simulation=data, logic_equivalence=proof)


if __name__ == "__main__":
    if len(sys.argv)==3 and sys.argv[1]=="--imem":
        root = Path(sys.argv[2])
        result = lec(root,"groq_native_imem",512)
        unread = re.findall(r"(\d+)\((\d+)\) Unmatched reference\(implementation\) unread points",
                            (root/"fm.log").read_text())
        require(len(set(unread))==1, "check unused registers")
        result["unread_reference"],result["unread_implementation"] = map(int,unread[0])
    else:
        result = collect(*map(Path, sys.argv[1:]))
    print(json.dumps(result, indent=2))
