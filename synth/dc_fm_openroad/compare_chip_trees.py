"""Compare exact product endpoint sets and an independently verified tree ECO."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re

from check_chip_grt import single
from compare_chip_map_sta import compare


def rows(path):
    lines = path.read_text().splitlines()
    if len(lines) < 3 or lines[0].split() != ["Startpoint", "Endpoint", "Slack"] or set(lines[1]) != {"-"}:
        raise ValueError(f"Missing report header in {path}")
    result = {}
    for line in lines[2:]:
        if not line.strip():
            continue
        start, _, end, _, slack = line.split()
        if end in result or not re.fullmatch(r"-?\d+\.\d{4}", slack):
            raise ValueError(f"Duplicate endpoint or bad slack in {path}")
        result[end] = (start, float(slack))
    return result


def stats(points):
    slacks = [s for _, s in points.values()]
    return dict(endpoints=len(points), violating=sum(s < 0 for s in slacks),
                worst_ps=min(slacks), tns_ps=round(sum(min(s, 0) for s in slacks), 4))


def detail(path, points, c, delay, group):
    report = path.read_text()
    bench = stats(points)
    end = single(r"^Endpoint: (\S+)", report)
    slack = float(single(r"^\s*([-\d.]+)\s+slack \(\w+\)", report))
    if (single(r"^Path Group: (\S+)", report) != group
            or single(r"^Path Type: (\S+)", report) != delay
            or single(r"^Corner: (\S+)", report) != c
            or "clock network delay (ideal)" not in report
            or abs(slack - bench["worst_ps"]) > .02
            or not any(pin.split("/")[0] == end and abs(s - slack) <= .02
                       for pin, (_, s) in points.items())):
        raise ValueError(f"Detail disagrees with summary in {path}")
    return report


def products(folder):
    targets = (folder / "targets.tcl").read_text()
    cells = json.loads((folder / "targets.json").read_text())["products"]
    banks = single(r"^set banks \[get_cells \{([^}]+)\}\]", targets).split()
    names = single(r"^set prod \[get_cells \{([^}]+)\}\]", targets).split()
    if len(set(cells)) != 8192 or len(cells) != 8192 or cells != names or len(set(banks)) != 2 or len(banks) != 2:
        raise ValueError("Wrong product or selector targets")
    # chip_mxm_paths lists east then west, in (column, row, bit) order.
    expected = {cell + "/D": banks[i // 4096] + "/QN" for i, cell in enumerate(cells)}
    data = {}
    for c in ("tt", "ss"):
        for delay in ("max", "min"):
            key = f"{c}_{delay}"
            full = rows(folder / f"{key}_products.rpt")
            bank = rows(folder / f"{key}_banks.rpt")
            if full.keys() != expected.keys() or {p: t[0] for p, t in bank.items()} != expected:
                raise ValueError(f"Missing product or incorrect bank side in {key}")
            if any(full[p][1] > bank[p][1] + .02 for p in full):
                raise ValueError("Restricted search worse than unrestricted search")
            text = detail(folder / f"{key}_bank_detail.rpt", bank, c, delay, "core")
            if single(r"^Startpoint: (\S+)", text) not in banks:
                raise ValueError("Wrong bank register")
            suffix = "product" if delay == "max" else "min_product_detail"
            detail(folder / f"{c}_{suffix}.rpt", full, c, delay, "core")
            data[key + "_products"] = full
            data[key + "_banks"] = bank
    return data

def resets(folder, expected):
    data = {}
    for c in ("tt", "ss"):
        for delay, check in (("max", "recovery"), ("min", "removal")):
            key = f"{c}_{delay}"
            points = rows(folder / f"{key}_reset.rpt")
            if points.keys() != expected:
                raise ValueError(f"Reset endpoints differ in {key}")
            text = detail(folder / f"{key}_reset_detail.rpt", points, c, delay, "asynchronous")
            reg = single(r"^Startpoint: (\S+)", text)
            if (f"({check} check against rising-edge clock core)" not in text
                    or "core_rst_n (net)" not in text or {r[0] for r in points.values()} != {reg + "/QN"}):
                raise ValueError("Missing core reset timing check")
            data[c + "_" + check] = stats(points)
    return data


def pc_origins(data):
    # In this FF map QN feeds a named PC inverter. Avoid inferring bit
    # identities from the arithmetic order of generated instance numbers.
    bits = {n: int(k) for n, k in re.findall(
        rb"\bINV\w+_ASAP7_75t_R _\d+_ \(\s*\.A\((_\d+_)\),\s*"
        rb"\.Y\(\\gen_superlane\[0\]\.pc_sl \[(\d+)\]\)", data)}
    return {ff.decode() + "/QN": f"pc_sl[{bits[n]}]" for ff, n in re.findall(
        rb"\bDFF\w+_ASAP7_75t_R (_\d+_) \([^;]*?\.QN\((_\d+_)\)", data) if n in bits}


def launches(names, points):
    result = {}
    for start, slack in points.values():
        entry = result.setdefault(start, dict(signal=names.get(start), endpoints=0, violating=0))
        entry["endpoints"] += 1
        entry["violating"] += int(slack < 0)
    return result


def reset_pins(data, digest):
    if sha256(data).hexdigest() != digest:
        raise ValueError("Reference reset netlist differs from STA")
    pins = set()
    for cell in data.split(b";"):
        if b"(core_rst_n)" in cell:
            for inst, port in re.findall(rb"\bDFF\w+ (_\d+_) \([^;]*?\.(RESETN|SETN)\(core_rst_n\)", cell):
                pins.add((inst + b"/" + port).decode())
    if len(pins) < 1 or len(pins) != data.count(b".RESETN(core_rst_n)") + data.count(b".SETN(core_rst_n)"):
        raise ValueError("Incomplete reset extraction")
    return pins

def coverage(raw, fanout):
    # Derived from the reference, independently of the insertion manifest.
    if "core_rst_n" in fanout:
        # Each appearance is either one .Y driver or an original sink.
        count = raw.count(b"(core_rst_n)") - 1
        if fanout["core_rst_n"] != count:
            raise ValueError("Partial core reset tree")
    if set(fanout) == {"core_rst_n"}:
        return
    for side in ("e", "w"):
        signal = "\\gen_superlane[0].u_lpu_core.mxm_" + side + "_active_bank_unused "
        pos = signal.encode()
        inv, = re.findall(rb"INVx1_ASAP7_75t_R _\d+_ \(\s*\.A\((_\d+_)\),\s*\.Y\(" +
                          re.escape(pos) + rb"\)", raw)
        # The original QN -> inverter A stays direct. All other sinks are leaves.
        if (fanout.get(signal) != 2181 or fanout.get(inv.decode()) != 2183
                or raw.count(b"(" + pos + b")") != 2182 or raw.count(b"(" + inv + b")") != 2185):
            raise ValueError("Incomplete MXM bank fanout on " + side)


def proof(folder, original, mapped):
    meta = json.loads((folder / "verified.json").read_text())
    if (meta["sha256_before"] != original or meta["sha256_normalized"] != original
            or meta["sha256_after"] != mapped):
        raise ValueError("STA and tree proof netlists differ")
    lines = (folder / "inputs.sha256").read_text().splitlines()
    if [r.split()[0] for r in lines[:2]] != [original, mapped]:
        raise ValueError("Unexpected LEC inputs")
    hashes = {Path(name).name: digest for digest, name in (r.split(maxsplit=1) for r in lines)}
    for path in ("reference.sv", "implementation.v", "verified.json"):
        if sha256((folder / path).read_bytes()).hexdigest() != hashes[path]:
            raise ValueError(f"Changed cut or receipt {path}")
    log = (folder / "fm.log").read_text()
    if ("FM_EQUIV_PASS top=groq_chip_tree_cut mode=asap7_v" not in log.splitlines()
            or not re.search(r"^Verification SUCCEEDED", log, re.M)
            or re.search(r"^\s*Error:|^Verification (FAILED|NOT RUN)", log, re.M)
            or "No unmatched points." not in (folder / "fm/unmatched.rpt").read_text()
            or int(single(r"^ +(\d+) Passing compare points", log)) != meta["outputs"]
            or set(re.findall(r"^ +(\d+) Matched primary inputs,", log, re.M)) != {str(meta["inputs"])}):
        raise ValueError("No complete cut equivalence proof")
    return {k: meta[k] for k in ("inputs", "outputs", "buffers", "max_buffer_pins", "max_depth")}


def timing_scope(text, digest):
    """Compare the probes after checking the per-netlist identity marker."""
    scope = text.split("# Tree diagnostics\n")[0]
    markers = [line for line in scope.splitlines() if line.startswith("# KV_OUTPUTS")]
    if not markers:
        return scope
    if markers != ["# KV_OUTPUTS " + digest]:
        raise ValueError("Wrong KV probe identity")
    return re.sub(r"^# KV_OUTPUTS [a-f0-9]{64}$", "# KV_OUTPUTS", scope, flags=re.M)


def compare_trees(old, new, lec, reference):
    result = compare(old, new)
    result["stage"] = "unplaced, ideal clocks, explicit buffer ECO, no wire RC or automatic repair"
    result["tree_cut_lec"] = proof(lec, result["baseline"]["mapped_sha256"], result["candidate"]["mapped_sha256"])
    if (old / "targets.json").read_bytes() != (new / "targets.json").read_bytes():
        raise ValueError("Different MXM targets")
    before = timing_scope((old / "targets.tcl").read_text(), result["baseline"]["mapped_sha256"])
    after = timing_scope((new / "targets.tcl").read_text(), result["candidate"]["mapped_sha256"])
    if before != after:
        raise ValueError("Changed timing searches")
    base, test = products(old), products(new)
    for name, observed in [("baseline", base), ("candidate", test)]:
        result[name]["summary"] = {k: stats(pts) for k, pts in observed.items()}
    raw = reference.read_bytes()
    expected = reset_pins(raw, result["baseline"]["mapped_sha256"])
    fanout = json.loads((lec / "verified.json").read_text())["by_root"]
    coverage(raw, fanout)
    for folder, label in ((old, "baseline"), (new, "candidate")):
        has_reset = "# Tree diagnostics\n" in (folder / "targets.tcl").read_text()
        if label == "candidate" and "core_rst_n" in fanout and not has_reset:
            raise ValueError("Missing recovery/removal reports after reset edits")
        if has_reset:
            result[label]["core_reset"] = resets(folder, expected)
    pc = pc_origins(raw)
    if (new / "fetch.json").is_file():
        row = json.loads((new / "fetch.json").read_text())["row"]
        pc.update({ff + "/QN": f"row[{i // 8}][{i % 8}]" for i, ff in enumerate(row)})
    result["candidate"]["setup_launches"] = {
        c: launches(pc, test[c + "_max_products"]) for c in ("tt", "ss")}
    result["pairs"] = {}
    for k, points in base.items():
        diffs = [test[k][p][1] - v[1] for p, v in points.items()]
        result["pairs"][k] = dict(better=sum(d > 0 for d in diffs), worse=sum(d < 0 for d in diffs),
                                  unchanged=diffs.count(0.0))
    return result


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("baseline", type=Path)
    ap.add_argument("candidate", type=Path)
    ap.add_argument("lec", type=Path)
    ap.add_argument("--reference", type=Path, required=True, help="Original mapped Verilog for sink coverage")
    args = ap.parse_args()
    print(json.dumps(compare_trees(args.baseline, args.candidate, args.lec, args.reference), indent=2))
