"""Audit unfiltered setup and hold searches by clock group, before placement."""
import argparse
import hashlib
import json
from pathlib import Path
import re

from check_chip_grt import single

SDC = "592dc3ffbb961e233de892052dbabfcb148f6a38ffbad0ba99a6e66fb2ba20a1"
ROW = re.compile(r"(\S+)(?:\s+\([^)]+\))?\s+(\S+)(?:\s+\([^)]+\))?\s+(-?\d+\.\d{4})")


def read_points(lines):
    if next(lines).split() != ["Startpoint", "Endpoint", "Slack"] or set(next(lines).strip()) != {"-"}:
        raise ValueError("Expected full endpoint summary")
    points = {}
    for line in lines:
        if not line.strip():
            continue
        match = ROW.fullmatch(line.strip())
        if not match:
            raise ValueError(f"Malformed path row: {line!r}")
        start, end, value = match.groups()
        if end in points:
            raise ValueError(f"Duplicate endpoint {end}")
        points[end] = start, float(value)
    if not points or len(points) >= 131072:
        raise ValueError("Empty or truncated endpoint table")
    return points


def check_worst(text, corner, group, delay, points):
    for field, value in [("Corner", corner), ("Path Group", group), ("Path Type", delay)]:
        if single("^" + field + r": (\S+)", text) != value:
            raise ValueError(f"Incorrect {field}")
    if "clock network delay (ideal)" not in text:
        raise ValueError("Expected ideal clock")
    start = single(r"^Startpoint: (\S+)", text)
    end = single(r"^Endpoint: (\S+)", text)
    value, status = single(r"^\s*(-?\d+\.\d{4})\s+slack \((MET|VIOLATED)\)", text)
    worst = float(value)
    found = end if end in points else end + "/D"
    slacks = [s for _, s in points.values()]
    if (found not in points or abs(points[found][1] - worst) > .02
            or abs(min(slacks) - worst) > .02 or ((worst < 0) != (status == "VIOLATED"))):
        raise ValueError(f"Detail and endpoint summary disagree at {end}")
    return dict(start=start, end=end, worst_ps=worst,
                endpoints=len(points), violating=sum(s < 0 for s in slacks),
                negative_sum_ps=round(sum(s for s in slacks if s < 0), 4))


def electrical(root, stem):
    detail = (root / f"{stem}_worst.rpt").read_text()
    rows = (root / f"{stem}.rpt").read_text()
    status = single(r"\((MET|VIOLATED)\)\s*$", detail)
    fail = rows.count("(VIOLATED)")
    if bool(fail) != (status == "VIOLATED") or "(MET)" in rows:
        raise ValueError(f"Electrical reports disagree for {stem}")
    return fail


def check(root):
    log = (root / "sta.log").read_text()
    if log.splitlines().count("ASAP7_GROUP_STA_DONE") != 1 or re.search(r"^Error[: ]", log, re.M):
        raise ValueError("Failed or truncated STA")
    data = (root / "map.sdc").read_bytes()
    if hashlib.sha256(b"".join(line for line in data.splitlines(keepends=True)
                               if not line.startswith(b"#"))).hexdigest() != SDC:
        raise ValueError("SDC differs from the reference map")
    lines = (root / "inputs.sha256").read_text().splitlines()
    inputs = {Path(p).name: h for h, p in (line.split(maxsplit=1) for line in lines)}
    if (len(lines) != 14 or len(inputs) != 14 or len([p for p in inputs if p.endswith(".lib")]) != 10
            or inputs["map.sdc"] != hashlib.sha256(data).hexdigest()):
        raise ValueError("Missing STA inputs")
    # Keep coverage warnings separate from measured slack.
    result = dict(mapped_sha256=inputs.pop("groq_lpu_chip_top_mapped.v"),
                  inputs=inputs, setup_check_lines=len((root / "coverage.rpt").read_text().splitlines()))
    reference = {}
    for c in ("tt", "ss"):
        row = {}
        for group in ("core", "host_clk"):
            for delay in ("max", "min"):
                stem = f"{c}_{group}_{delay}"
                with (root / (stem + "_endpoints.rpt")).open() as f:
                    points = read_points(f)
                ends = set(points)
                if reference.setdefault(group, ends) != ends:
                    raise ValueError(f"Endpoint sets differ for {stem}")
                row[f"{group}_{delay}"] = check_worst(
                    (root / f"{stem}.rpt").read_text(), c, group, delay, points)
        for limit in ("max_slew", "max_capacitance"):
            row[limit + "_violations"] = electrical(root, f"{c}_{limit}")
        result[c] = row
    if (reference["core"] & reference["host_clk"] or "s_axis_tready" not in reference["host_clk"]
            or not {"kv_in_ready_o", "kv_pending_o"} <= reference["core"]):
        raise ValueError("Invalid core and host path grouping")
    return result


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("root", type=Path)
    print(json.dumps(check(ap.parse_args().root), indent=2))
