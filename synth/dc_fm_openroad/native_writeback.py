"""Generate and audit staged Formality checks at the matrix writeback bus.

The initial selection is derived from an actual outer matching run. The final
stage must have no selection, no exclusions, and 1,024 extra proof obligations.
This script never treats an inconclusive result as verification success.
"""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re

from native_bank_receipt import require, single
from native_fm_inventory import PAIR, REPORTS, inventory
from native_outer_boxes import check

FLOW = Path(__file__).resolve().parent
TOP = "groq_native_cluster"
KIND = {"BBPin": "pin", "Port": "port", "DFF": "cell", "DFF0": "cell", "Cut": "net"}
BUS = TOP+"/matrix_words"
WIDTH = 1024
SIZE = 86765


def digest(file):
    return sha256(file.read_bytes()).hexdigest()


def original(base):
    d = inventory(base)
    require(d["top"] == TOP, "need an uncut outer inventory")
    return {name: KIND[k] for rpt in REPORTS.values()
            for k, name, _, _ in PAIR.findall((base/rpt).read_text())}


def prepare(base, out, variant):
    for f in ("outer.v", "native_fakeram_bb.sv", "live.json"):
        require(digest(base/f) == digest(out/f), "different "+f)
    for folder in ("rtl", "sram_ip"):
        def files(path):
            return {p.name:digest(p) for p in (path/folder).glob("*.sv")}
        require(files(base) == files(out) and files(base), "RTL input drift")
    drivers = re.findall(r"\.Z\(matrix_words\[(\d+)\]\)", (out/"outer.v").read_text())
    require(sorted(map(int, drivers)) == list(range(WIDTH)), "matrix driver count")
    names = original(base)
    require(len(names) == SIZE, "original selection size")
    for kind, n in (("cell", 16369), ("port", 195), ("pin", 70201)):
        rows = sorted("r:/WORK/"+name for name, t in names.items() if t == kind)
        require(len(rows) == n and not any(re.search(r'[*?{}\s]', s) for s in rows), kind)
        with (out/(kind+".names")).open("x") as f:
            f.write("\n".join(rows)+"\n")
    spec = (FLOW/"native_outer_fm.tcl").read_text()
    setup, verify = spec.split("\nmatch\n")
    require(verify.startswith("report_black_boxes"), "unexpected comparison setup")
    step = (FLOW/"native_writeback.tcl").read_text()
    if variant == "top":
        step = step.replace("set verification_timeout_limit 0:55:00",
                            "set verification_datapath_effort_level low\n"
                            "set verification_timeout_limit 2:10:00", 1)
        step = step.replace("0:32:00", "1:10:00")
        step = step.replace("set verification_effort_level Low",
                            "set verification_effort_level Low\n"
                            "set verification_partition_timeout_limit 0:03:00")
    with (out/"proof.tcl").open("x") as f:
        f.write(setup+"\n"+step)


def audit(path):
    hashes = {}

    def read(name):
        f = path/name
        hashes[name] = digest(f)
        return f.read_text()

    log = read("fm.log")
    require(not re.search("^Error:", log, re.M) and "OUTER_BOUNDARY_OK" in log.splitlines(), "FM error")
    require("remove_verify_points -all" in log.splitlines() and
            "set ok [verify -incremental]" in log.splitlines(), "unrestricted stage missing")
    for name in ("pre_match_boxes.rpt", "black_boxes.rpt"):
        require(sum(check(read(name)).values()) == 769, "black box boundary")
    for name in ("exclusions.rpt", "final_exclusions.rpt"):
        require(re.search(r"^Don't verify points: +None$", read(name), re.M), "excluded points")
    require("Verify points: None" in read("final_selection.rpt").splitlines(), "final selection")
    for name in ("unmatched.rpt", "after.rpt"):
        require("No unmatched points." in read(name).splitlines(), "unmatched points")
    cuts = read("cutpoints.rpt")
    nets = {BUS+f"[{i}]" for i in range(WIDTH)}
    expected = Counter((s, name) for s in "ri" for name in nets)
    require(Counter(re.findall(r"^net +([ri]):/WORK/(\S+)", cuts, re.M)) == expected and
            re.search(r"User Defined Cutpoint Black Boxes:\s+None", cuts), "cutpoint population")
    selected = Counter((KIND[k], obj) for k, obj in re.findall(
        r"^ +\(MATCHED\) +\((\w+)\) +(r:/WORK/\S+)", read("first_selection.rpt"), re.M))
    requested = Counter((k, name) for k in ("pin", "port", "cell")
                        for name in read(k+".names").splitlines())
    require(requested == selected and len(requested) == sum(requested.values()) == SIZE,
            "original point set")
    output = dict(outer_netlist_sha256=digest(path/"outer.v"),
                  proof_tcl_sha256=digest(path/"proof.tcl"), comparison_points=SIZE+WIDTH)
    priority_zero = set()
    initial_constants = None
    for prefix, label in [("first_", "priority"), ("", "complete")]:
        summary = read(prefix+"status.rpt" if prefix else "complete_status.rpt")
        counts = {}
        kind_counts = {}
        seen_ref, seen_impl = Counter(), set()
        for state, name in REPORTS.items():
            text = read(prefix+name)
            pairs = PAIR.findall(text)
            require(len(pairs) == len(re.findall("^ +(?:Hard : +)?Ref ", text, re.M))
                    == len(re.findall("^ +Impl ", text, re.M)), "malformed report "+name)
            reported = re.findall("^"+r"(\d+) "+state+" compare points", text, re.M)
            require(reported == [str(len(pairs))] if pairs else
                    "No "+state.lower()+" compare points." in text, "point count "+name)
            counts[state] = len(pairs)
            kind_counts[state] = Counter(p[0] for p in pairs)
            for k, ref, ik, impl in pairs:
                require(ref.startswith(TOP+"/") and impl.startswith(TOP+"/") and
                        (KIND[ik], impl) not in seen_impl, "invalid or duplicate pair")
                if prefix and state == "Passing" and k == ik == "DFF0" and ref == impl:
                    priority_zero.add(ref)
                if k == "Cut" or ik == "Cut":
                    require(ref in nets and ref == impl and ik == k, "cutpoint mismatch")
                seen_impl.add((KIND[ik], impl))
                seen_ref[KIND[k], "r:/WORK/"+ref] += 1
        expected = requested.copy()
        if not prefix:
            expected.update(("net", "r:/WORK/"+n) for n in nets)
            require("Only a subset" not in summary, "restricted verification")
        constants = int(single(r"^  Constant reg +(\d+) +0 +\d+", summary))
        if prefix:
            initial_constants = constants
        elif seen_ref != expected:
            # Do not relax the success criterion. Account for the observed
            # reclassification only in the inconclusive diagnostic.
            require("Verification INCONCLUSIVE" in summary.splitlines(), "different proof count")
            spare = {f"{TOP}/cache/stripe[{s}].mem/gen_banks[{b}].gen_sub_macro[{j}].u_sram_macro/"
                     f"{reg}_reg[{bit}]" for s in range(4) for b in range(4) for j in range(2)
                     for reg in ("asap7_spare_rd_q", "spare_word") for bit in range(72)}
            require(priority_zero == spare and len(spare) == constants-initial_constants == 4608,
                    "unexpected constant reclassification")
            reclassified = Counter(("cell", "r:/WORK/"+n) for n in spare)
            require(expected-seen_ref == reclassified, "unexpected missing points")
            expected.subtract(reclassified)
            expected = +expected
            output["reclassified_zero_registers"] = len(spare)
        require(seen_ref == expected, "missing or repeated proof obligations")
        result = single(r"^Verification (\w+)", summary)
        for state, n in counts.items():
            value = re.findall(r"^ +(\d+) "+state+" compare points", summary, re.M)
            require(value == [str(n)] or (n == 0 and not value), "summary "+state)
        output[label] = dict(result=result, counts=counts, by_reference_type=kind_counts,
                             constant_registers_not_compared=constants)
    output["sha256"] = hashes
    output["outer_proven"] = (output["complete"]["result"] == "SUCCEEDED" and
                              output["complete"]["counts"]["Passing"] == SIZE+WIDTH and
                              "FM_OUTER_WITH_CUTS top="+TOP in log.splitlines())
    return output


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path)
    cli.add_argument("--base", type=Path, help="existing uncut diagnostic to derive the selection")
    cli.add_argument("--variant", choices=["storage", "top"], default="top")
    args = cli.parse_args()
    if args.base:
        prepare(args.base, args.out, args.variant)
    else:
        report = audit(args.out)
        print(json.dumps(report, indent=2))
        if not report["outer_proven"]:
            raise SystemExit(1)
