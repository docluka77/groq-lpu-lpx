"""Account for both MXMs without changing the SRAM boundary of the LPU proof."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
from native_bank_receipt import require, digest, single
from native_fm_inventory import PAIR, REPORTS, inventory
from native_matrix_report import check_boundary

FLOW = Path(__file__).resolve().parent
TOP = "groq_native_lpu_link"


def names(netlist):
    top = "groq_mxm_slice_16_8_128_32_2_1_1"
    v = netlist.read_text()
    require(sorted(re.findall(r"^  "+top+r" (\w+) \(", v, re.M)) == ["u_mxm_e", "u_mxm_w"], "unexpected MXM mapping")
    m, = re.findall(r"^module "+top+r" \(.*?^endmodule", v, re.M | re.S)
    lines = []
    nets = set()
    for unit, out, width, lsb, pattern in [
        ("DW02_mult","PRODUCT",32,8,"mult_314_5"),
        ("DW01_add","SUM",27,0,"add_319_2"),
    ]:
        cells = re.findall(r"  "+top+"_"+unit+r"_\d+ ("+pattern+r"\w*) \((.*?)\);",m,re.S)
        require(len(cells) == 128, "unexpected MXM mapping")
        coords = set()
        for inst, body in cells:
            wires = dict(re.findall(r"\.(\w+)\((.*?)\)", body, re.S))
            p = [w.strip() for w in wires[out].strip().strip("{}").split(",")][::-1]
            require(len(p) == width and all(w.startswith("SYNOPSYS_UNCONNECTED__") for w in p[:lsb]), "unexpected MXM mapping")
            require(all(re.fullmatch("N[0-9]+",w) for w in p[lsb:]), "unexpected MXM mapping")
            if unit=="DW01_add":
                c,r = re.search(r"pe_term\[(\d+)\]\[(\d+)\]",wires["A"]).groups()
                require(not int(r)%2 and f"pe_term[{c}][{int(r)+1}]" in wires["B"], "unexpected MXM mapping")
                coords.add((int(c),int(r)//2))
            for bit in range(lsb,width):
                require(p[bit] not in nets, "unexpected MXM mapping")
                nets.add(p[bit])
                lines.append(f"{inst} {out} {bit} {p[bit]}\n")
        if unit=="DW01_add":
            require(coords == {(c,r) for c in range(16) for r in range(8)}, "unexpected MXM mapping")
    require(len(nets) == len(lines) == 6528, "unexpected MXM mapping")
    return "".join(lines)


def script():
    setup, _ = (FLOW/"native_matrix_fm.tcl").read_text().split("\nmatch\n")
    return setup+"\n"+(FLOW/"native_lpu_arithmetic.tcl").read_text()


def prepare():
    for name, body in [("ops.names", names(Path("sub.v"))), ("quick.tcl", script())]:
        with Path(name).open("x") as f:
            f.write(body)


def binding(log):
    require(Path("quick.tcl").read_text() == script(), "script mismatch")
    ops = names(Path("sub.v"))
    require(Path("ops.names").read_text() == ops, "operator drift")
    pins = Path("mxm_pins.rpt").read_text().splitlines()
    require(len(pins) == 21248, "binding count")
    result = {}
    mapping = {}
    index = 0
    for mxm in ("u_mxm_e", "u_mxm_w"):
        base = f":/WORK/{TOP}/u_core/{mxm}/"
        for line in ops.splitlines():
            inst, port, bit, net = line.split()
            prefix = mxm+" "+line+" "
            require(pins[index].startswith(prefix), "operator order")
            r, i = pins[index][len(prefix):].split()
            m = re.fullmatch("r"+base+r"(fm_N[\da-fA-F]+)\[(\d+)\]", r)
            require(m and m[2] == bit and mapping.setdefault(inst, m[1]) == m[1] and
                    i == "i"+base+net, "operator connection")
            result[r] = (i, mxm+"/"+port)
            index += 1
        for c in range(16):
            for row in range(16):
                for b in range(16):
                    suffix = base+f"gen_multiprec_array.pe_prod16[{c}][{row}][{b}]"
                    require(pins[index] == f"{mxm} pe_prod16 {c} {row} {b} r{suffix} i{suffix}", "PE connection")
                    result["r"+suffix] = ("i"+suffix, mxm+"/pe_prod16")
                    index += 1
    require(len(mapping) == len(set(mapping.values())) == 256 and
            len(result) == len({i for i, _ in result.values()}) == 21248, "aliases")
    matches = re.findall(r"^Set a match between the following objects:\n\s+(r:\S+)\n\s+(i:\S+)", log, re.M)
    require(Counter((r, i) for r, i in matches if r in result) ==
            Counter((r, i) for r, (i, _) in result.items()), "user matches")
    cuts = Path("cutpoints.rpt").read_text()
    nets = Counter(result.keys())+Counter(i for i, _ in result.values())
    require(Counter(re.findall(r"^net +(\S+)", cuts, re.M)) == nets and
            re.search(r"User Defined Cutpoint Black Boxes:\s+None", cuts) and
            Counter(re.findall(r"^Set cutpoint at '(\S+)'", log, re.M)) == nets, "cutpoints")
    return result



def restored(parent, base):
    import os
    here = Path.cwd()
    try:
        os.chdir(parent)
        previous = audit(base)
        require(previous["result"] == "INCONCLUSIVE", "expected an inconclusive checkpoint")
        ops = binding(Path("fm.log").read_text())
    finally:
        os.chdir(here)
    require(Path("increment.tcl").read_text() == (FLOW/"native_lpu_increment.tcl").read_text(),
            "incremental script mismatch")
    require(digest(Path("saved.fss")) == digest(parent/"fmwork/formality_auto.fss"), "checkpoint changed")
    for name in ("pre_match_boxes.rpt", "black_boxes.rpt", "cutpoints.rpt", "unmatched.rpt",
                 "final_exclusions.rpt", "final_selection.rpt"):
        def clean(p):
            return re.sub(r"^Date +:.*$", "", p.read_text(), flags=re.M)
        require(clean(Path(name)) == clean(parent/name), "restored boundary mismatch "+name)
    status = Path("restored_status.rpt").read_text()
    require(single(r"^Verification (\w+)", status) == previous["result"] and
            "Only a subset" not in status, "wrong restored result")
    for key, value in previous["counts"].items():
        n = re.findall(r"^ +(\d+) "+key+" compare points", status, re.M)
        require(n == [str(value)] or (not n and not value), "checkpoint count "+key)
    return ops, previous

def audit(base, parent=None):
    if parent:
        cuts, previous = restored(parent, base)
    else:
        result = inventory(base)
        require(result["top"] == TOP and digest(base/"sub.v") == digest(Path("sub.v")), "different uncut gates")
        for folder in ("rtl", "sram_ip"):
            def manifest(d):
                return {p.name: digest(p) for p in (d/folder).glob("*.sv")}
            require(manifest(base) == manifest(Path(".")) and manifest(base), "RTL mismatch")
        for name in ("native_fakeram_bb.sv", "adapter.sv"):
            require(digest(base/name) == digest(Path(name)), "wrapper mismatch")
    expected = {pair for f in REPORTS.values() for pair in PAIR.findall((base/f).read_text())}
    require(len(expected) == 51183, "original count")
    # The uncut inventory timed out before propagation reached these exact
    # registers. The implementation was already classified as constant.
    agu = {f"{TOP}/u_core/u_mem_{side}/u_{direction}_agu/{reg}_q_reg[{bit}]"
           for side in "ew" for direction in ("rd", "wr") for reg in ("idx1", "accum1")
           for bit in range(10)}
    before = {("DFF", n, "DFF0", n) for n in agu}
    after = {("DFF0", n, "DFF0", n) for n in agu}
    require(before <= expected and len(before) == 80, "AGU inventory")
    expected = (expected - before) | after
    top, boxes = check_boundary("lpu")
    log = Path("fm.log").read_text()
    markers = (("restore_session saved.fss", "set ok [verify -incremental]") if parent else
               ("BOUNDARY_OK "+top, "MXM_BIND 21248", "set ok [verify]"))
    require(not re.search("^Error:", log, re.M) and
            all(log.splitlines().count(x) == 1 for x in markers), "FM error")
    last = log.split("Matching Results")[-1]
    require("0(0) Unmatched reference(implementation) primary inputs, black-box outputs" in last,
            "unmatched primary inputs")
    require(re.search(r"^Don't verify points: +None$", Path("final_exclusions.rpt").read_text(), re.M)
            and "Verify points: None" in Path("final_selection.rpt").read_text().splitlines(), "scope")
    def unmatched(path):
        return Counter(re.findall(r"^  Ref +(\w+) +(\S+)", Path(path).read_text(), re.M))
    require(unmatched("unmatched.rpt") == unmatched("after.rpt") and
            "4128 Unmatched points (4128 reference, 0 implementation)" in Path("after.rpt").read_text(),
            "changed unmatched points")
    if not parent:
        cuts = binding(log)
    summary = Path("complete_status.rpt").read_text()
    state = single(r"^Verification (\w+)", summary)
    require(re.findall(r"^Verification (\w+)", log, re.M) == [state] and
            "Only a subset" not in summary, "verification scope")
    matched = sum(map(int, re.findall(r"^ +(\d+) Compare points matched by", last, re.M)))
    require(matched == len(expected)+len(cuts) == 72431, "matched points")
    groups = {}
    counts = {}
    seen = set()
    original = set()
    for status, name in REPORTS.items():
        data = Path(name).read_text()
        pairs = PAIR.findall(data)
        require(len(pairs) == len(re.findall("^ +(?:Hard : +)?Ref ", data, re.M))
                == len(re.findall("^ +Impl ", data, re.M)), "malformed "+name)
        if pairs:
            require(re.findall(r"^(\d+) "+status+" compare points", data, re.M) == [str(len(pairs))], name)
        else:
            require("No "+status.lower()+" compare points." in data, name)
        n = re.findall(r"^ +(\d+) "+status+" compare points", summary, re.M)
        require(n == [str(len(pairs))] or (not n and not pairs), "inconsistent "+status)
        groups[status] = Counter()
        counts[status] = len(pairs)
        for rk, r, ik, i in pairs:
            if rk == "Cut" or ik == "Cut":
                key = "r:/WORK/"+r
                require(rk == ik and key in cuts and key not in seen and
                        cuts[key][0] == "i:/WORK/"+i, "cut mismatch "+key)
                seen.add(key)
                groups[status][cuts[key][1]] += 1
            else:
                p = (rk, r, ik, i)
                require(p in expected and p not in original, "invalid original pair "+str(p))
                original.add(p)
                groups[status][rk+"/"+ik] += 1
    require(original == expected and seen == set(cuts), "unaccounted points")
    files = ["sub.v", "ops.names", "quick.tcl", "mxm_pins.rpt", "cutpoints.rpt", "fm.log",
             "unmatched.rpt", "after.rpt", "pre_match_boxes.rpt", "black_boxes.rpt",
             "complete_status.rpt", "final_exclusions.rpt", "final_selection.rpt", *REPORTS.values()]
    extra = {}
    if parent:
        files = ["increment.tcl", "restored_status.rpt", "saved.fss", *files[4:]]
        extra["parent_sha256"] = previous["sha256"]
        was = set(PAIR.findall((parent/"passing.rpt").read_text()))
        now = set(PAIR.findall(Path("passing.rpt").read_text()))
        require(was <= now, "lost earlier passing pairs")
        extra["new_passing_pairs"] = len(now - was)
    success = (state == "SUCCEEDED" and counts["Passing"] == matched
               and "FM_EQUIV_PASS top="+top in log.splitlines())
    require((state == "SUCCEEDED") == success, "incomplete success")
    return dict(**extra, result=state, matched=matched, passing_all_matched=success,
                original=len(original), cuts=len(seen), counts=counts, groups=groups,
                unmatched_reference_dff0x=4128, unmatched_implementation=0,
                black_boxes_per_side=boxes, sha256={f:digest(Path(f)) for f in files})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--prepare", action="store_true")
    action.add_argument("--base", type=Path)
    parser.add_argument("--resume-from", type=Path)
    args = parser.parse_args()
    if args.prepare:
        prepare()
    else:
        info = audit(args.base.resolve(), args.resume_from and args.resume_from.resolve())
        print(json.dumps(info, indent=2))
        if not info["passing_all_matched"]:
            raise SystemExit(1)
