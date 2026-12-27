"""Audit the direct 16-lane DOT class.db comparison, including every sum bit."""
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import sys

TOP = "groq_mxfp8_nvfp4_dot_engine"
FLOW = Path(__file__).resolve().parent
OUTPUTS = dict(block_zero_skipped_o=1, dot_accum_o=32, dot_fp32_o=32, nan_inf_flag_o=1,
               unaccum_dot_o=32, valid_o=1, zero_skip_lanes_o=6)
REGISTERS = dict(OUTPUTS, s1_accum_clear_q=1, s1_accum_en_q=1, s1_act_scale_q=8,
                 s1_block_zero_skip_q=1, s1_nan_inf_q=1, s1_tree_sum_q=32,
                 s1_valid_q=1, s1_wt_scale_q=8, s1_zero_skip_lanes_q=6)


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


def check_points(report):
    expected = set()
    for kind, signals in (("Port", OUTPUTS), ("DFF", REGISTERS)):
        for signal, width in signals.items():
            for bit in range(width):
                name = signal + ("_reg" if kind == "DFF" else "")
                if width > 1:
                    name += f"_{bit}_" if kind == "DFF" else f"[{bit}]"
                expected.add((kind, name))
    sides = []
    for side, design in (("Ref", f"r:/WORK/{TOP}_P_LANES16"), ("Impl", f"i:/WORK/{TOP}")):
        rows = re.findall(r"^\s*" + side + r"\s+(\S+)\s+(\S+)\s*$", report, re.M)
        named = {(kind, f"{design}/{name}") for kind, name in expected}
        require(len(rows) == len(named) == 269 and set(rows) == named, side + " point set")
        sides.append([(kind, path.rsplit("/", 1)[1]) for kind, path in rows])
    require(sides[0] == sides[1], "mismatched reference/implementation pairs")


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def audit(root):
    for name in ("reports", "inputs", "source"):
        subprocess.run(["sha256sum", "--quiet", "-c", name + ".sha256"], cwd=root, check=True)
    require((root / "status.txt").read_text().strip() == "stage=complete exit=0", "launcher")
    source = (root / "source.sha256").read_text().splitlines()
    for path in (FLOW.parents[1] / "rtl" / (TOP + ".sv"), FLOW / "dc_dot_ultra.tcl",
                 FLOW / "fm_equiv.tcl", FLOW / "run_dot_dc.sh", FLOW / "fm_local.sh"):
        require([s[:64] for s in source if s.endswith("/" + path.name)] == [digest(path)], path)
    require(digest(root / "dot.sv") == digest(FLOW.parents[1] / "rtl" / (TOP + ".sv")), "RTL")
    log = (root / "fm.log").read_text()
    require(re.findall(r"^Verification (\S+)", log, re.M) == ["SUCCEEDED"], "verification")
    require(f"FM_EQUIV_PASS top={TOP} mode=dc_db" in log, "wrong comparison")
    require("281 Matched primary inputs" in log and "269 Compare points matched by name" in log,
            "match coverage")
    require(re.search(r"^Passing \(equivalent\)\s+0\s+0\s+0\s+0\s+105\s+164\s+0\s+269\s*$",
                      log, re.M), "port, DFF and cut totals")
    check_points((root / "fm/passing.rpt").read_text())
    for kind in ("aborted", "failing", "unverified", "unmatched"):
        text = (root / "fm" / (kind + ".rpt")).read_text()
        marker = "No unmatched points." if kind == "unmatched" else f"No {kind} compare points."
        require(marker in text.splitlines() and not re.search(r"^\s*(Ref|Impl)\s", text, re.M), kind)
    guidance, = re.findall(
        r"^Total\s+:\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*$", log, re.M)
    accepted, rejected, pending, unprocessed, total = map(int, guidance)
    require(accepted == total > 0 and not (rejected or pending or unprocessed), "SVF")
    qor = (root / "dc/qor.rpt").read_text()

    def metric(label):
        value, = re.findall(r"^ *" + re.escape(label) + r": +([-\d.]+) *$", qor, re.M)
        return float(value)

    require(metric("Critical Path Clk Period") == 1.2 and metric("Sequential Cell Count") == 164,
            "DC configuration")
    names = ("dot.sv", "dc/dot.v", "dc/dot.svf", "dc/qor.rpt", "fm.log", "fm/passing.rpt",
             "fm/unverified.rpt", "fm/failing.rpt", "fm/aborted.rpt", "fm/unmatched.rpt")
    return dict(passing=269, primary_inputs=281, outputs=105, dff=164, sum_bits=32,
                failing=0, aborted=0, unverified=0, unmatched=0, cuts=0, svf_accepted=accepted,
                svf_rejected=0, leaf_cells=int(metric("Leaf Cell Count")),
                class_db=dict(period=1.2, levels=int(metric("Levels of Logic")),
                              setup=metric("Critical Path Slack"), hold=metric("Worst Hold Violation"),
                              cell_area=metric("Cell Area")),
                sha256={name: digest(root / name) for name in names})


if __name__ == "__main__":
    print(json.dumps(audit(Path(sys.argv[1]).resolve(strict=True)), indent=2))
