"""Audit a full guided LPU run, without cutpoints or a verify-point list."""
from collections import Counter
import json
from pathlib import Path
import re
from native_bank_receipt import digest, fingerprints, require, single
from native_fm_inventory import PAIR, REPORTS
from native_matrix_report import check_boundary

TOP = "groq_native_lpu_link"


def scope():
    top, boxes = check_boundary("lpu", guided=True)
    require(top == TOP, "wrong LPU top")
    log = Path("fm.log").read_text()
    require(not re.search(r"^Error:", log, re.M), "FM error")
    require("BOUNDARY_OK "+TOP in log.splitlines(), "boundary not checked")
    script = Path("guided.tcl").read_text()
    require("set_svf [split $::env(FM_SVF)]" in script.splitlines() and
            re.findall(r"^set ok .*", script, re.M) == ["set ok [verify]"] and
            log.splitlines().count("set ok [verify]") == 1, "wrong verification command")
    require(not re.search(r"\bset_(?:cutpoint|constant|dont_verify_points|verify_points)\b", script),
            "restricted verification")
    require("Verify points: None" in Path("final_selection.rpt").read_text().splitlines() and
            "Don't verify points:   None" in Path("final_exclusions.rpt").read_text().splitlines(),
            "selected or excluded points")
    cuts = Path("cutpoints.rpt").read_text()
    require(re.search(r"^User Defined Cutpoints:\s+None$", cuts, re.M) and
            re.search(r"^User Defined Cutpoint Black Boxes:\s+None$", cuts, re.M) and
            not re.search(r"^net +\S+", cuts, re.M), "cuts")
    last = log.split("Matching Results")[-1]
    matched = sum(map(int, re.findall(r"^ +(\d+) Compare points matched by", last, re.M)))
    require(matched == 51183, "match count")
    for key in ("compare points", "primary inputs, black-box outputs"):
        require("0(0) Unmatched reference(implementation) "+key in last, "unmatched "+key)
    lines = re.findall(r"^ *(\w+) +: +(\d+) +(\d+) +(\d+) +(\d+) +(\d+) *$", log, re.M)
    guidance = {}
    for key, *values in lines:
        if key in ("environment", "multiplier", "reg_constant", "map", "share", "tree", "uniquify", "Total"):
            require(key not in guidance, "duplicate guidance")
            row = list(map(int, values))
            require(sum(row[:4]) == row[4] and not any(row[2:4]), "unfinished guidance")
            guidance[key] = row
    require(guidance["multiplier"] == [130, 0, 0, 0, 130] and
            guidance["reg_constant"] == [4128, 0, 0, 0, 4128], "guidance drift")
    require(guidance["Total"] == [sum(v[j] for k, v in guidance.items() if k != "Total")
                                  for j in range(5)], "guidance totals")
    return log, boxes, matched, guidance


def audit():
    files = fingerprints(Path("inputs.sha256"))
    require({"sub.v", "guided.tcl", "groq_native_cluster.svf", "adapter.sv"} <= set(files),
            "missing proof inputs")
    log, boxes, matched, guidance = scope()
    status = Path("complete_status.rpt").read_text()
    state = single(r"^Verification (\w+)", status)
    require(re.findall(r"^Verification (\w+)", log, re.M) == [state] and
            "Only a subset" not in status, "verification scope")
    require("No unmatched points." in Path("after.rpt").read_text().splitlines(), "after")
    ref_seen, impl_seen, counts, classes = set(), set(), {}, {}
    for label, name in REPORTS.items():
        body = Path(name).read_text()
        pairs = PAIR.findall(body)
        require(len(pairs) == len(re.findall(r"^ +(?:Hard : +)?Ref ", body, re.M))
                == len(re.findall(r"^ +Impl ", body, re.M)), "report syntax "+name)
        totals = re.findall(r"^ +(\d+) "+label+" compare points", status, re.M)
        require(totals == [str(len(pairs))] or (not totals and not pairs), "count "+label)
        if pairs:
            require(re.findall(r"^(\d+) "+label+" compare points", body, re.M)
                    == [str(len(pairs))], name)
        else:
            require("No "+label.lower()+" compare points." in body, name)
        classes[label] = Counter()
        for rk, r, ik, i in pairs:
            require(r.startswith(TOP+"/") and i.startswith(TOP+"/") and "Cut" not in (rk, ik),
                    "unexpected point")
            require(r not in ref_seen and i not in impl_seen, "duplicate pair")
            ref_seen.add(r)
            impl_seen.add(i)
            classes[label][rk+"/"+ik] += 1
        counts[label] = len(pairs)
    require(len(ref_seen) == len(impl_seen) == matched, "incomplete coverage")
    passed = state == "SUCCEEDED" and counts["Passing"] == matched
    require(passed == (state == "SUCCEEDED") == ("FM_EQUIV_PASS top="+TOP in log.splitlines()),
            "inconsistent outcome")
    reports = ["fm.log", "black_boxes.rpt", "pre_match_boxes.rpt", "unmatched.rpt", "after.rpt",
               "complete_status.rpt", "final_selection.rpt", "final_exclusions.rpt", "cutpoints.rpt",
               *REPORTS.values()]
    return dict(top=TOP, result=state, matched=matched, counts=counts, classes=classes,
                black_boxes_per_side=boxes, unmatched_compare_points=0,
                unmatched_reference_unread=int(single(r"^ *(\d+)\(0\) Unmatched reference\(implementation\) unread points",
                                                    log.split("Matching Results")[-1])),
                guidance_columns=["accepted", "rejected", "pending", "unprocessed", "total"],
                guidance=guidance, input_sha256=files, report_sha256={n:digest(Path(n)) for n in reports})


if __name__ == "__main__":
    result = audit()
    print(json.dumps(result, indent=2))
    if result["result"] != "SUCCEEDED":
        raise SystemExit(1)
