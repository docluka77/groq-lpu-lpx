"""Locate LPX launch and capture cells in the pre-placement Yosys export."""
import argparse
import json
from pathlib import Path
import re

PRODUCT = re.compile(
    rb"\.D\(\\gen_superlane\[0\]\.u_lpu_core\.u_mxm_([ew])\.gen_int8_cols\."
    rb"gen_col\[(\d+)\]\.u_col\.gen_pe_row\[(\d+)\]\.u_pe_mul\.p \[(\d+)\]\)")
CELL = re.compile(rb"\s*(\w+)_ASAP7_75t_R (_\d+_) \(")


def locate(mapped):
    cells = {}
    source = {}
    triggers = {}
    for row in mapped.read_bytes().split(b";"):
        match = CELL.match(row)
        if not match:
            continue
        master, inst = match.groups()
        name = inst.decode()
        if master.startswith(b"DFF"):
            [qn] = re.findall(rb"\.QN\(([^)]+)\)", row)
            if qn in source:
                raise ValueError("Duplicate QN")
            source[qn] = name
            prod = PRODUCT.search(row)
            if prod:
                bit = (prod[1].decode(), *(int(x) for x in prod.groups()[1:]))
                if bit in cells or not master.startswith(b"DFFHQN"):
                    raise ValueError("Unexpected product flop " + name)
                cells[bit] = name
        elif b".Y(csr_mbist_en)" in row:
            if "mbist" in triggers or not master.startswith(b"INV"):
                raise ValueError("Unexpected MBIST driver")
            [triggers["mbist"]] = re.findall(rb"\.A\(([^)]+)\)", row)
        elif b".Y(effective_icu_en)" in row:
            if "icu" in triggers:
                raise ValueError("Duplicate ICU driver")
            triggers["icu"] = name + "/Y"
    expect = {(s, c, r, b) for s in "ew" for c in range(16)
              for r in range(16) for b in range(16)}
    if set(cells) != expect or len(set(cells.values())) != 8192:
        raise ValueError("Incomplete MXM product register identification")
    return dict(products=[cells[k] for k in sorted(cells)],
                mbist=source[triggers["mbist"]], icu=triggers["icu"])


def emit(names):
    print("set prod [get_cells {" + " ".join(names["products"]) + "}]")
    print("set mbist [get_cells " + names["mbist"] + "]")
    print("set icu [get_pins " + names["icu"] + "]")
    print(r"""
if {[llength $prod] != 8192 || [llength $mbist] != 1 || [llength $icu] != 1} {
    error "Missing post-route LPX cells"
}
foreach corner {tt ss} {
    report_checks -corner $corner -path_delay max -from $mbist -digits 4 > $work/${corner}_mbist.rpt
    report_checks -corner $corner -path_delay max -through $icu -digits 4 > $work/${corner}_icu.rpt
    report_checks -corner $corner -path_delay max -to $prod -digits 4 > $work/${corner}_product.rpt
    report_checks -corner $corner -path_delay max -from $prod -digits 4 > $work/${corner}_reduce.rpt
}
puts "MXM_PATHS products=[llength $prod] mbist=[get_full_name $mbist] icu=[get_full_name $icu]"
""")


def validate(root):
    from check_chip_grt import single
    names = json.loads((root / "targets.json").read_text())
    cells = set(names["products"])
    if len(cells) != 8192:
        raise ValueError("Invalid product targets")
    for corner in ("tt", "ss"):
        data = {}
        for scope in ("mbist", "icu", "product", "reduce"):
            text = (root / (corner + "_" + scope + ".rpt")).read_text()
            if (single(r"^Path Group: (\S+)", text) != "core"
                    or single(r"^Path Type: (\S+)", text) != "max"
                    or single(r"^Corner: (\S+)", text) != corner):
                raise ValueError("Incorrect path group, delay or corner")
            start = single(r"^Startpoint: (\S+)", text)
            end = single(r"^Endpoint: (\S+)", text)
            if ((scope == "mbist" and start != names["mbist"])
                    or (scope == "icu" and names["icu"] not in text.split())
                    or (scope == "product" and end not in cells)
                    or (scope == "reduce" and start not in cells)):
                raise ValueError("Missing timing target " + scope)
            slack, status = single(r"^\s*([-\d.]+)\s+slack \((\w+)\)", text)
            data[scope] = dict(start=start, end=end, slack_ps=float(slack), status=status)
        count = root / (corner + "_max_nonpositive.rpt")
        if count.exists():
            # Worst path per endpoint from the unrestricted report. Another
            # launch can mask a violating MXM reduction or a control path.
            seen = dict(mbist_launch=0, product_capture=0, product_launch=0, total=0)
            for line in count.read_text().splitlines():
                if not line.strip() or line.lstrip().startswith(("Startpoint", "---")):
                    continue
                src, _, dst, _, slack = line.split()
                if float(slack) > 0:
                    raise ValueError("Unexpected positive slack")
                seen["total"] += 1
                seen["mbist_launch"] += src.split("/")[0] == names["mbist"]
                seen["product_capture"] += dst.split("/")[0] in cells
                seen["product_launch"] += src.split("/")[0] in cells
            ref = json.loads((root / "metrics.json").read_text())
            if seen["total"] != ref["nonpositive_path_counts"][corner + "_max"]:
                raise ValueError("Incomplete path summary")
            data["nonpositive_summary"] = seen
        yield corner, data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    options = parser.add_mutually_exclusive_group(required=True)
    options.add_argument("--mapped", type=Path)
    options.add_argument("--check", type=Path)
    args = parser.parse_args()
    if args.check:
        print(json.dumps(dict(validate(args.check)), indent=2))
    else:
        design = locate(args.mapped)
        Path("targets.json").write_text(json.dumps(design) + "\n")
        emit(design)
