#!/usr/bin/env python3
"""Validate archived DOT stage and sum-cut proofs without running the tools."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

FLOW = Path(__file__).resolve().parent
REPO = FLOW.parents[1]
TOP = "groq_mxfp8_nvfp4_dot_engine"
RTL = f"rtl/{TOP}.sv"
BASE = "a5fd3c1d23679b5728b1e99b92f8a27234837577"
REF = "a5b16679f75cb836fa6fa4a593533fa899a23257d51fc1b285c8e62f33b9de56"
IMPL = "3f9ddfe6fc8cd40bf6a15d53d1651c8d274df6a6ec283ad808748856cc0d98cb"

# Fixed outputs of the reviewed instrumentation, independent of checkout path.
PROBES = {
    "dot_ref.sv": "23b8fcb0d8ca73bbdebb63f0416094b3595d0caa25f62535483ce86b2e4b1aa7",
    "dot_impl.sv": "dded9029967f49b22e34e960d6dc465ecada2a2eb1bdda89a6608010f9c88143",
    "dot_step_ref.sv": "796879621b3f6a4a2b60187da62834b3a3a21853c2e38b78d7dc65d91a7189d7",
    "dot_step_impl.sv": "651a8a0302d6336e8897d76218531ba67478b4d990e3fa5a3057aff4aaac8dec",
    "ref/" + RTL: "4f1efd22cde3430c2c78dda8ec3f6ae6aa3f0066461c0370b0bb0f4f314c7766",
    "impl/" + RTL: "39d5b6b99ae4f263df11009fc31965cf6b35e31101241334eb7fd09ea29730f1",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def manifest(root, name, files):
    # Never open a path supplied by a manifest. Reject omissions and duplicates.
    lines = (root / name).read_text().splitlines()
    require(len(lines) == len(files), f"{root/name}: wrong entry count")
    for item in files:
        path = root / item
        require(path.resolve().is_relative_to(root) and path.is_file(), f"bad path: {path}")
        value = digest(path)
        require(f"{value}  {item}" in lines, f"{root/name}: bad digest or name for {item}")
        if item in PROBES:
            require(value == PROBES[item], f"unreviewed probe: {path}")


def sources(root, name, scripts, harnesses):
    # Original absolute paths are labels only. The mainline RTL may still
    # be the reference, but both proof snapshots must be the reviewed trial.
    lines = (root / name).read_text().splitlines()
    require(lines and lines[0].startswith(IMPL + "  /") and lines[0].endswith("/" + RTL),
            f"{root/name}: missing reviewed implementation")
    prefix = lines[0][66:-len(RTL)]
    paths = [FLOW / s for s in scripts] + [REPO / "formal" / h for h in harnesses]
    expected = [f"{digest(p)}  {prefix}{p.relative_to(REPO)}" for p in paths]
    require(sorted(lines[1:]) == sorted(expected), f"{root/name}: proof scripts or harnesses differ")
    return prefix.rstrip("/")


def sat(root, launcher, prefix, ys, log, targets):
    # Bind the actual Yosys commands as well as their ordered proof results.
    body = (FLOW / launcher).read_text().split(f"cat >{ys} <<YS\n")[1].split("\nYS\n")[0]
    body = body.replace("$REPO", prefix) + "\n"
    body += "".join(f"sat -verify -prove {t} 0\n" for t in targets if t.startswith("lane_bad"))
    require((root / ys).read_text() == body, f"unexpected commands: {root/ys}")
    text = (root / log).read_text()
    require(not re.search(r"(?im)^\s*error[: ]|^Import constraint", text)
            and text.count("End of script. Logfile hash:") == 1, f"incomplete or constrained: {root/log}")
    parts = re.split(r"(?m)^\d+\. Executing SAT pass .*?$", text)[1:]
    require(len(parts) == len(targets), f"wrong proof count: {root/log}")
    for part, target in zip(parts, targets):
        equation = "\\" + target.replace("[", " [") + " = 1'0"
        events = [s for s in part.splitlines() if s.startswith(
            ("Final constraint equation:", "Import proof-constraint:", "Final proof equation:", "SAT proof finished"))]
        require(events == ["Final constraint equation: { } = { }", "Import proof-constraint: " + equation,
                           "Final proof equation: " + equation, "SAT proof finished - no model found: SUCCESS!"],
                f"{root/log}: incomplete or unexpected SAT result for {target}")


def points(root, report, count):
    text = (root / report).read_text()
    rows = re.findall(rf"(?m)^ +(Ref|Impl) +(Port|DFF) +(?:Name\(Last\) +)?([ri]):/WORK/{TOP}_P_LANES16/(\S+) *$", text)
    ref = {(kind, name) for side, kind, box, name in rows if side == "Ref" and box == "r"}
    impl = {(kind, name) for side, kind, box, name in rows if side == "Impl" and box == "i"}
    require(len(rows) == 2 * count and len(ref) == count and ref == impl,
            f"{root/report}: missing, duplicate or unpaired points")
    return ref


def formality(root):
    host = (root / "host.log").read_text()
    require(re.search(rf"(?m)^Reference {BASE} CPUs \S+ P_LANES=16 mode_i=unrestricted proof=sum_cut$", host)
            and host.endswith((root / "inputs.sha256").read_text() + "IDENTICAL_RTL=0\n"),
            "not a distinct, unrestricted 16-lane sum-cut run")
    text = (root / "fm.log").read_text()
    lines = [" ".join(line.split()) for line in text.splitlines()]
    require(not re.search(r"(?im)^\s*error:", text)
            and [s for s in lines if s.startswith("Verification ")] == ["Verification SUCCEEDED"]
            and lines.count("DOT_sum_cut_VERIFY_SUCCEEDED") == 1, "Formality did not succeed")
    for label, value in (("Matched primary inputs, black-box outputs", "345"),
                         ("Unmatched reference(implementation) compare points", "0(0)"),
                         ("Unmatched reference(implementation) primary inputs, black-box outputs", "0(0)"),
                         ("Passing compare points", "269")):
        found = [s for s in lines if s.endswith(" " + label)]
        require(found and all(s == value + " " + label for s in found), "wrong " + label)
    require("Passing (equivalent) 0 0 0 0 105 164 0 269" in lines and
            "Failing (not equivalent) 0 0 0 0 0 0 0 0" in lines, "wrong FM point breakdown")
    for name, msg in (("unmatched", "No unmatched points."), ("failing", "No failing compare points.")):
        report = (root / (name + ".rpt")).read_text()
        require(report.split("\n\n")[-2:] == [msg, "1\n"] and not re.search(r"(?m)^ +(Ref|Impl) +", report),
                f"nonempty {name} report")
    passed = points(root, "passing.rpt", 269)
    matched = points(root, "matched.rpt", 614)
    pi = {"clk", "rst_n", "valid_i", "zero_skip_en_i", "accum_en_i", "accum_clear_i"}
    for port, width in (("mode", 3), ("act_stream", 128), ("wt_stream", 128),
                        ("act_scale_e8m0", 8), ("wt_scale_e8m0", 8), ("lemma_sum", 32), ("lemma_scaled", 32)):
        pi.update(f"{port}_i[{i}]" for i in range(width))
    require(sum(k == "DFF" for k, _ in passed) == 164 and
            matched == passed | {("Port", name) for name in pi}, "unexpected FM inputs or cuts")


def verify(stage, cut, expected=None):
    manifests = [stage / "results.sha256", cut / "reports.sha256"]
    hashes = [digest(p) for p in manifests]
    require(expected is None or hashes == expected, "unexpected top-level manifest hashes")
    manifest(stage, "results.sha256", ["proof.log", "host.log", "inputs.sha256"])
    manifest(stage, "inputs.sha256", ["reference.sv", "candidate.sv", "dot_impl.sv", "dot_ref.sv",
                                       "steps.ys", "sources.sha256"])
    manifest(stage, "reviewed.sha256", ["reference.sv", "candidate.sv"])
    manifest(cut, "reports.sha256", ["host.log", "inputs.sha256", "fm.log", "matched.rpt", "unmatched.rpt",
                                      "passing.rpt", "failing.rpt", "loop.log", "steps.sha256"])
    manifest(cut, "inputs.sha256", ["ref/" + RTL, "impl/" + RTL, "source.sha256"])
    manifest(cut, "steps.sha256", ["ref.original.sv", "impl.original.sv", "dot_step_ref.sv",
                                    "dot_step_impl.sv", "loop.ys"])
    require(digest(stage / "reference.sv") == digest(cut / "ref.original.sv") == REF and
            digest(stage / "candidate.sv") == digest(cut / "impl.original.sv") == IMPL,
            "unreviewed or inconsistent DOT snapshots")
    require(digest(REPO / RTL) in (REF, IMPL), "unexpected checkout RTL")
    a = sources(stage, "sources.sha256", ["probe_dot_stage.py", "prove_dot_stage.sh"],
                ["dot_local.sv", "dot_reduction_step.sv"])
    b = sources(cut, "source.sha256", ["run_dot_rtl_lec.sh", "fm_dot_rtl.tcl", "fm_local.sh", "flow_env.sh",
                                      "dot_sum_cut.py"], ["dot_loop_step.sv"])
    sat(stage, "prove_dot_stage.sh", a, "steps.ys", "proof.log",
        ["bad", "flags_bad", "scale_bad"] + [f"lane_bad[{i}]" for i in range(16)])
    sat(cut, "run_dot_rtl_lec.sh", b, "loop.ys", "loop.log", ["bad"])
    formality(cut)
    require(hashes == [digest(p) for p in manifests], "manifest changed while checking")
    return dict(status="DOT_COMPOSITION_PASS", stage_sat=19, loop_sat=1, fm_sum_cut=269,
                inputs=345, unmatched=0, reference=REF, candidate=IMPL,
                stage_manifest=hashes[0], cut_manifest=hashes[1])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", type=Path)
    parser.add_argument("cut", type=Path)
    parser.add_argument("--expect-manifests", nargs=2, metavar=("STAGE_SHA256", "CUT_SHA256"),
                        help="pin both top-level manifests to an independent run record")
    args = parser.parse_args()
    try:
        print(json.dumps(verify(args.stage.resolve(), args.cut.resolve(), args.expect_manifests), sort_keys=True))
    except (OSError, ValueError, IndexError) as error:
        sys.exit(f"DOT_COMPOSITION_FAIL: {error}")
