"""Name every ICU row register and check paths crossing its capture boundary."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re

from chip_pc_paths import pc_registers
from check_chip_grt import single


def reachability(data, regs, pc):
    """Cross-check no-path claims on the flattened gate DAG without SDC."""
    from chip_control_cones import cone
    from chip_mxm_paths import PRODUCT
    from chip_bank_select import PIN
    # Include buffers inserted by insert_chip_trees.py as well as ABC cells.
    cell = re.compile(rb"^  (\w+)_ASAP7_75t_R (_\d+_|lpx_eco_b\d+) \((.*?)\n  \);", re.S | re.M)
    parents = {}
    seq = {}
    prod = set()
    instances = 0
    for m in cell.finditer(data):
        kind, inst, body = m.groups()
        pins = dict(PIN.findall(body))
        instances += 1
        if kind.startswith(b"DFF"):
            if PRODUCT.search(body):
                prod.add(pins[b"D"])
            seq[pins[b"QN"]] = inst.decode()
        else:
            dst = pins.pop(b"Y")
            if dst in parents:
                raise ValueError("Multiple drivers")
            parents[dst] = tuple(pins.values())
    if instances != data.count(b"_ASAP7_75t_R ") or len(prod) != 8192:
        raise ValueError("Unsupported cell or missing product D pin")
    telem = {b"csr_prdata_o[%d]" % b for b in range(24, 30)}
    if not telem.issubset(parents):
        raise ValueError("Missing telemetry output driver")
    primary = set()
    for width, name in re.findall(rb"^  input (?:\[(\d+):0\] )?(\w+);$", data, re.M):
        if width:
            primary.update(name + b"[%d]" % k for k in range(int(width) + 1))
        else:
            primary.add(name)
    if not primary:
        raise ValueError("Missing top inputs")
    result = {}
    for name, inputs in (("product", prod), ("telemetry", telem)):
        nodes = cone(inputs, parents)
        sources = {seq[net] for net in nodes if net in seq}
        # An alias or an unparsed input must not make a fan-in look empty.
        unknown = [net for net in nodes if net not in seq and net not in parents
                   and net not in primary and net not in (b"1'b0", b"1'b1")]
        if unknown:
            raise ValueError(f"Unresolved {name} net {unknown[0]}")
        result[name] = dict(pc_bits=sorted(pc[f] for f in sources.intersection(pc)),
                            row_bits=[i for i, ff in enumerate(regs) if ff in sources])
    return result


def locate(mapped):
    pc = pc_registers(mapped)
    data = mapped.read_bytes()
    # The flattened first superlane supplies the shared instruction store.
    selectors = {}
    for inv, qn, sl, addr in re.findall(
            rb"^  INV\w+_ASAP7_75t_R (_\d+_) \(\s*\.A\((_\d+_)\),\s*"
            rb"\.Y\(\\u_imem\.gen_predecode\.gen_fetch\[(\d+)\]\.row_hit \[(\d+)\]\)", data, re.M):
        if qn in selectors:
            raise ValueError("Two row selects share one root")
        selectors[qn] = 8 * int(sl) + int(addr)
    if len(selectors) != 64 or set(selectors.values()) != set(range(64)):
        raise ValueError(f"Expected 64 registered row outputs, got {len(selectors)}")
    by_bit = {}
    for ff, qn in re.findall(rb"^  DFF\w+_ASAP7_75t_R (_\d+_) \([^;]*?\.QN\((_\d+_)\)", data, re.M):
        if qn in selectors:
            if selectors[qn] in by_bit:
                raise ValueError("Two drivers of a row register")
            by_bit[selectors[qn]] = ff.decode()
    regs = [by_bit[i] for i in range(64)]
    if len(set(regs)) != 64 or set(regs) & pc.keys():
        raise ValueError("Expected separate PC and row registers")
    return dict(mapped_sha256=sha256(data).hexdigest(), row=regs, pc=pc,
                cone=reachability(data, regs, pc))


def emit(info):
    print("set row_d [get_pins {" + " ".join(reg + "/D" for reg in info["row"]) + "}]")
    print("set pc_ff [get_cells {" + " ".join(sorted(info["pc"])) + "}]")
    print("set mxm_rows [get_cells {" + " ".join(info["row"][32:40] + info["row"][48:56]) + "}]")
    print(r"""
set apb_zero [get_ports {csr_prdata_o[24] csr_prdata_o[25] csr_prdata_o[26] csr_prdata_o[27] csr_prdata_o[28] csr_prdata_o[29]}]
if {[llength $row_d]!=64 || [llength $mxm_rows]!=16 || [llength $pc_ff]!=128 || [llength $apb_zero]!=6} {
    error "Incomplete LPX fetch coverage"
}
foreach c {tt ss} {
    # An empty PC query is only accepted with a full set of alternative
    # launch and capture checks. Do not convert a disconnected path to zero.
    report_checks -corner $c -path_delay max -from $pc_ff -to $prod -digits 4 > $work/${c}_pc_product.rpt
    report_checks -corner $c -path_delay max -from $pc_ff -to $apb_zero -digits 4 > $work/${c}_pc_apb.rpt
    report_checks -corner $c -path_delay max -from $mxm_rows -to $apb_zero -digits 4 > $work/${c}_row_apb.rpt
    report_checks -corner $c -path_delay max -from $mxm_rows -to $apb_zero -group_count 6 -endpoint_count 1 -format summary -no_line_splits -digits 4 > $work/${c}_row_apb_bits.rpt
    report_checks -corner $c -path_delay max -from $mxm_rows -to $prod -digits 4 > $work/${c}_row_product.rpt
    report_checks -corner $c -path_delay max -from $mxm_rows -to $prod -group_count 8192 -endpoint_count 1 -format summary -no_line_splits -digits 4 > $work/${c}_row_products.rpt
    foreach delay {max min} {
        set stem "$work/${c}_${delay}"
        report_checks -corner $c -path_delay $delay -to $row_d -digits 4 > ${stem}_row_detail.rpt
        report_checks -corner $c -path_delay $delay -to $row_d -group_count 64 -endpoint_count 1 -format summary -no_line_splits -digits 4 > ${stem}_rows.rpt
    }
}
""")


def verify(root, digest):
    from compare_chip_trees import rows, detail, stats
    info = json.loads((root / "fetch.json").read_text())
    if info["mapped_sha256"] != digest or set(info["pc"].values()) != set(range(128)):
        raise ValueError("Mismatched fetch register list")
    regs = info["row"]
    if len(regs) != 64 or len(set(regs)) != 64:
        raise ValueError("Wrong row count")
    expected = set(range(32, 40)) | set(range(48, 56))
    for name in ("product", "telemetry"):
        trace = info["cone"][name]
        if trace["pc_bits"] or not expected.issubset(trace["row_bits"]):
            raise ValueError(f"Unexpected structural PC or missing MXM row on {name}")
    products = json.loads((root / "targets.json").read_text())["products"]
    if len(set(products)) != 8192:
        raise ValueError("Wrong product count")
    result = {}
    for c in ("tt", "ss"):
        data = {}
        for label in ("pc_product", "pc_apb", "pc", "pc101"):
            if (root / f"{c}_{label}.rpt").read_text().strip() != "No paths found.":
                raise ValueError(f"Expected no combinational path from PC in {c}_{label}")
        for delay in ("max", "min"):
            stem = f"{c}_{delay}"
            points = rows(root / f"{stem}_rows.rpt")
            if points.keys() != {r + "/D" for r in regs}:
                raise ValueError("Missing ICU row capture")
            text = detail(root / f"{stem}_row_detail.rpt", points, c, delay, "core")
            data[delay + "_row_inputs"] = dict(**stats(points), start=single(r"^Startpoint: (\S+)", text),
                                               end=single(r"^Endpoint: (\S+)", text))
        directed = rows(root / f"{c}_row_products.rpt")
        # chip_mxm_paths emits the east array first and west second.
        by_side = {s: {r + "/QN" for r in regs[8*s:8*s+8]} for s in (4, 6)}
        if directed.keys() != {r + "/D" for r in products}:
            raise ValueError("Incomplete row to product coverage")
        for i, cell in enumerate(products):
            if directed[cell + "/D"][0] not in by_side[6 if i < 4096 else 4]:
                raise ValueError("Wrong MXM row launch")
        report = detail(root / f"{c}_row_product.rpt", directed, c, "max", "core")
        idx = products.index(single(r"^Endpoint: (\S+)", report))
        if single(r"^Startpoint: (\S+)", report) + "/QN" not in by_side[6 if idx < 4096 else 4]:
            raise ValueError("Wrong detailed product launch")
        data["row_products"] = stats(directed)
        ports = rows(root / f"{c}_row_apb_bits.rpt")
        if (ports.keys() != {f"csr_prdata_o[{b}]" for b in range(24, 30)}
                or any(pin not in by_side[4] | by_side[6] for pin, _ in ports.values())):
            raise ValueError("Missing row to APB path")
        data["row_apb_bits"] = stats(ports)
        text = detail(root / f"{c}_row_apb.rpt", ports, c, "max", "core")
        start = single(r"^Startpoint: (\S+)", text)
        end = single(r"^Endpoint: (\S+)", text)
        if (start + "/QN" not in by_side[4] | by_side[6] or single(r"^Corner: (\S+)", text) != c
                or single(r"^Path Type: (\S+)", text) != "max" or single(r"^Path Group: (\S+)", text) != "core"
                or not re.fullmatch(r"csr_prdata_o\[2[4-9]\]", end)):
            raise ValueError("Wrong row or APB endpoint")
        data["row_apb"] = dict(start=start, end=end, slack_ps=float(
            single(r"^\s*([-\d.]+)\s+slack \(\w+\)", text)))
        result[c] = data
    return result


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mapped", type=Path)
    args = ap.parse_args()
    info = locate(args.mapped)
    Path("fetch.json").write_text(json.dumps(info, indent=2) + "\n")
    emit(info)
