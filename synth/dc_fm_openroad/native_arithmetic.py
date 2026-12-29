"""Bind and audit the elaborated dequant operators of groq_native_cluster.

Every arithmetic cut creates a new proof obligation. The expected point
population comes from the uncut diagnostic, not the verify summary.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

from native_bank_receipt import require, digest, single
from native_fm_inventory import PAIR, REPORTS
from native_outer_boxes import check
from native_writeback import FLOW, TOP, KIND, WIDTH, SIZE, original

OPS = ("mult_146_C433", "mult_146_2_C433", "div_147_C433", "div_147_2_C433")
PREFIX = ":/WORK/"+TOP+"/"


def operators(path):
    text = path.read_text()
    pins, products, types = [], {}, set()
    for op in OPS:
        cells = re.findall(r"  groq_native_cluster_(\w+) ("+op+r"(?:_G[0-9]+)?) \((.+?)\);", text, re.S)
        require({name for _, name, _ in cells} ==
                {op} | {op+f"_G{i}" for i in range(2, 33)} and len(cells) == 32, op)
        div = op.startswith("div")
        out = "quotient" if div else "PRODUCT"
        width = 32 if div else 64
        for design, inst, body in cells:
            require(design not in types and re.fullmatch(
                r"DW_div_tc_\d+" if div else r"DW02_mult_\d+", design), "DW type "+design)
            types.add(design)
            ports = dict(re.findall(r"\.(\w+)\((.*?)\)", body, re.S))

            def bits(port):
                return [x.strip() for x in ports[port].strip().strip("{}").split(",")][::-1]

            lane = inst[len(op):]
            wires = bits(out)
            require(len(wires) == (96 if op == OPS[1] else 64), "output width "+inst)
            require(all(re.fullmatch(r"N\d+", w) for w in wires[:width])
                    and all(w.startswith("SYNOPSYS_UNCONNECTED__") for w in wires[width:]),
                    "live output bits "+inst)
            if op == OPS[0]:
                products[lane] = wires
            if op == OPS[1]:
                require(bits("A") == products[lane], "product chain "+inst)
            pins.extend(f"{inst} {out.upper()} {out} {bit} {wires[bit]}" for bit in range(width))
    require(len({s.split()[-1] for s in pins}) == len(pins) == 6144, "reused implementation net")
    return "\n".join(pins)+"\n"


def script():
    setup, verify = (FLOW/"native_outer_fm.tcl").read_text().split("\nmatch\n")
    require(verify.startswith("report_black_boxes"), "unexpected outer template")
    return setup+"\n"+(FLOW/"native_arithmetic.tcl").read_text()


def prepare(path):
    for name, body in (("ops.names", operators(path/"outer.v")), ("proof.tcl", script())):
        with (path/name).open("x") as f:
            f.write(body)


def bindings(path, log):
    require((path/"proof.tcl").read_text() == script(), "modified proof")
    pins = operators(path/"outer.v")
    require((path/"ops.names").read_text() == pins, "operator drift")
    bound = (path/"arith_pins.rpt").read_text().splitlines()
    require(len(bound) == 6144, "incomplete binding")
    result, buses = {}, {}
    for line, actual in zip(pins.splitlines(), bound):
        inst, _, _, bit, net = line.split()
        require(actual.startswith(line+" "), "operator order")
        ref, impl = actual[len(line)+1:].split()
        match = re.fullmatch("r"+PREFIX+r"(fm_N[0-9a-fA-F]+)\[(\d+)\]", ref)
        require(match and match[2] == bit and impl == "i"+PREFIX+net, "wrong pin "+actual)
        require(buses.setdefault(inst, match[1]) == match[1], "split bus")
        result[ref] = (impl, inst.split("_G")[0])
    require(len(result) == 6144 and len(set(buses.values())) == len(buses) == 128, "operator aliases")
    pairs = re.findall(r"^Set a match between the following objects:\n\s+(r:\S+)\n\s+(i:\S+)", log, re.M)
    require(Counter((r, i) for r, i in pairs if r in result) ==
            Counter((r, i) for r, (i, _) in result.items()), "operator matching")
    for bit in range(WIDTH):
        suffix = PREFIX+f"matrix_words[{bit}]"
        result["r"+suffix] = ("i"+suffix, "matrix_words")
    expected = Counter(result.keys())+Counter(i for i, _ in result.values())
    cuts = (path/"cutpoints.rpt").read_text()
    require(Counter(re.findall(r"^net +(\S+)", cuts, re.M)) == expected and
            re.search(r"User Defined Cutpoint Black Boxes:\s+None", cuts) and
            Counter(re.findall(r"^Set cutpoint at '(\S+)'", log, re.M)) == expected, "cutpoints")
    return result


def audit(path, base):
    require(digest(path/"outer.v") == digest(base/"outer.v"), "uncut gate drift")
    expected = original(base)
    require(len(expected) == SIZE, "uncut population")
    return verify_population(path, expected)


def verify_population(path, expected, *, implementation=None):
    """Check every original pair and every additional arithmetic obligation."""
    hashes = {}

    def read(name):
        f = path/name
        hashes[name] = digest(f)
        return f.read_text()

    log = read("fm.log")
    require(not re.search("^Error:", log, re.M) and all(x in log.splitlines() for x in
            ("OUTER_BOUNDARY_OK", "OPERATORS_BOUND 6144", "set ok [verify]")), "FM error")
    for name in ("pre_match_boxes.rpt", "black_boxes.rpt"):
        require(sum(check(read(name), prefetch=implementation is not None).values()) == 769, "boundary")
    require(re.search(r"^Don't verify points: +None$", read("final_exclusions.rpt"), re.M)
            and "Verify points: None" in read("final_selection.rpt").splitlines(), "scope")
    for name in ("unmatched.rpt", "after.rpt"):
        require("No unmatched points." in read(name).splitlines(), "unmatched points")
    cuts = bindings(path, log)
    for name in ("proof.tcl", "ops.names", "arith_pins.rpt", "cutpoints.rpt", "outer.v"):
        hashes[name] = digest(path/name)
    summary = read("complete_status.rpt")
    result = single(r"^Verification (\w+)", summary)
    require(re.findall(r"^Verification (\w+)", log, re.M) == [result] and
            "Only a subset" not in summary, "inconsistent result")
    matched = sum(map(int, re.findall(r"^ +(\d+) Compare points matched by", log.split("Matching Results")[-1], re.M)))
    require(matched == len(expected)+len(cuts), "match total")
    seen, invoked, states, types, sources = set(), set(), {}, {}, {}
    for state, filename in REPORTS.items():
        text = read(filename)
        pairs = PAIR.findall(text)
        require(len(pairs) == len(re.findall("^ +(?:Hard : +)?Ref ", text, re.M))
                == len(re.findall("^ +Impl ", text, re.M)), "malformed "+filename)
        reported = re.findall(r"^(\d+) "+state+" compare points", text, re.M)
        require(reported == [str(len(pairs))] if pairs else
                "No "+state.lower()+" compare points." in text, "point count "+filename)
        counts = re.findall(r"^ +(\d+) "+state+" compare points", summary, re.M)
        require(counts == [str(len(pairs))] or (not counts and not pairs), "summary "+state)
        states[state] = len(pairs)
        types[state] = Counter(k for k, _, _, _ in pairs)
        sources[state] = Counter()
        for k, ref, ik, impl in pairs:
            if k == "Cut" or ik == "Cut":
                key = "r:/WORK/"+ref
                require(k == ik and key in cuts and key not in invoked and
                        cuts[key][0] == "i:/WORK/"+impl, "cut mismatch "+key)
                sources[state][cuts[key][1]] += 1
                invoked.add(key)
            else:
                name = ref if implementation is None else implementation[ref]
                require(ref in expected and name == impl and ref not in seen and
                        KIND[k] == KIND[ik] == expected[ref], "wrong original pair "+ref)
                seen.add(ref)
    require(invoked == set(cuts), "unaccounted cuts")
    constants = int(single(r"^  Constant reg +(\d+) +0 +\d+", summary))
    missing = set(expected)-seen
    if missing:
        spares = {f"{TOP}/cache/stripe[{s}].mem/gen_banks[{b}].gen_sub_macro[{j}].u_sram_macro/"
                  f"{reg}_reg[{bit}]" for s in range(4) for b in range(4) for j in range(2)
                  for reg in ("asap7_spare_rd_q", "spare_word") for bit in range(72)}
        require(result == "INCONCLUSIVE" and missing == spares and constants == 5648, "missing pairs")
    success = (result == "SUCCEEDED" and states["Passing"] == matched
               and "FM_OUTER_WITH_CUTS top="+TOP in log.splitlines())
    require((result == "SUCCEEDED") == success, "incomplete success")
    return dict(result=result, matched=matched, original=len(seen), cuts=len(cuts),
                counts=states, reference_types=types, cut_sources=sources,
                constant_registers_not_compared=constants, missing_original=len(missing),
                outer_proven=success, sha256=hashes)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out", type=Path)
    phase = cli.add_mutually_exclusive_group(required=True)
    phase.add_argument("--prepare", action="store_true")
    phase.add_argument("--base", type=Path, help="uncut diagnostic with full inventories")
    args = cli.parse_args()
    if args.prepare:
        prepare(args.out)
    else:
        report = audit(args.out, args.base)
        print(json.dumps(report, indent=2))
        if not report["outer_proven"]:
            raise SystemExit(1)
