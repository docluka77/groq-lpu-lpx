"""Audit a replicated native RTLIL design before and after definition reuse."""
from hashlib import sha256
import json
from pathlib import Path
import re
import sys


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def totals(stat):
    _, detail = stat.read_text().split("=== design hierarchy ===")
    return detail[detail.rindex("   Number of wires:"):].strip()


def audit(original, work):
    metadata = json.loads((work/"shares.json").read_text())
    for base, name in ((original,"initial.il"), (work,"shares.il")):
        require(sha256((base/name).read_bytes()).hexdigest()==metadata["sha256"][name],name)
    before, after = totals(original/"initial.stat"), totals(work/"shares.stat")
    require(before==after, "expanded statistics differ")
    require(re.search(r"^ +fakeram7_2048x39 +944$",after,re.M), "SRAM loss")
    require(metadata["instances"]==5845 and metadata["macros"]==944, "instance drift")
    log=(work/"census.log").read_text()
    require("Found and reported 0 problems." in log and "ERROR:" not in log, "census check")
    require("Removed 0 unused modules." in log, "unexpected unreachable module")
    cleaned=work/"cleaned.il"
    require(cleaned.is_file() and cleaned.stat().st_size, "missing RTLIL")
    counts=dict(re.findall(r"Number of ([\w ]+): +(\d+)$", after,re.M))
    counts={k.replace(" ","_"):int(v) for k,v in counts.items()}
    return dict(scope="Post-elaboration RTLIL hierarchy and opt_clean before technology mapping",
                **metadata, file_sizes_bytes={f.name:f.stat().st_size for f in
                [original/"initial.il",work/"shares.il",cleaned]},
                expanded_stats_equal=True,expanded_before_opt_clean=counts,check_problems=0,
                cleaned_sha256=sha256(cleaned.read_bytes()).hexdigest())


if __name__ == "__main__":
    print(json.dumps(audit(Path(sys.argv[1]), Path(sys.argv[2])),indent=2))
