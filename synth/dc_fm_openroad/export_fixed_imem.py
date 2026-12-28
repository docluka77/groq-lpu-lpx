"""Export verified fixed-launch STA details for IMEM buffer selection."""
import argparse
import json
from pathlib import Path

from check_chip_groups import check_worst, read_points
from chip_imem_compare import CORNERS, SIDES, digest, verify
from chip_imem_grant import NET, common
from chip_masked_imem import select
from group_chip_slacks import registers, require


def manifest(path, files):
    with path.open("x") as out:
        for f in files:
            print(digest(f), f.resolve(), sep="  ", file=out)


def export(source, directed, masked, out):
    verify(directed)
    sta = masked / "after"
    verify(sta)
    result = json.loads((masked / "result.json").read_text())
    pins, targets = select(json.loads((directed / "row_paths.json").read_text()))
    require(result["targets"] == targets and
            {k: tuple(v) for k, v in result["launch"].items()} == pins, "Selection changed")
    require(result["before"]["map_sha256"] == (directed / "inputs.sha256").read_text().split()[0],
            "Stale competing paths")
    require(result["after"]["reports_sha256"] == digest(sta / "reports.sha256") and
            result["after"]["map_sha256"] == (sta / "inputs.sha256").read_text().split()[0],
            "Stale fixed-launch search")
    names = registers(source, result["after"]["map_sha256"])
    require((directed / "map.sdc").read_bytes() == (sta / "map.sdc").read_bytes(), "SDC changed")
    rows, reports = {}, {}
    for c in CORNERS:
        with (sta / (c + "_row_endpoints.rpt")).open() as f:
            points = read_points(f)
        src, launch = pins["row"]
        require({s for s, _ in points.values()} == {src}, "Mixed row launches")
        for side in SIDES:
            key = c + "_" + side
            end = targets[key]["end"]
            path = sta / (key + ".rpt")
            data = path.read_bytes()
            detail = check_worst(data.decode(), c, "core", "max", {end: points[end]})
            require(detail["start"] + "/QN" == src and detail["end"] + "/D" == end and
                    detail["worst_ps"] == result["after"][key], "Wrong fixed terminals or slack")
            reports[key] = data
            rows[key] = dict(corner=c, launch=launch, start=src, end=end,
                             search="fixed_row_to_fifo_capture", detail_sha256=digest(path),
                             detail_slack_ps=detail["worst_ps"], nets=[m[1].decode() for m in NET.finditer(data)])
        pin, signal = pins["fifo2"]
        rows[c + "_from_fifo2"] = dict(corner=c, launch=signal, start=pin, search="fixed_launch")
    common(rows, reports, names)
    out.mkdir()
    (out / "map.sdc").write_bytes((sta / "map.sdc").read_bytes())
    (out / "targets.json").write_text(json.dumps(targets, indent=2) + "\n")
    (out / "row_paths.json").write_text(json.dumps(rows, indent=2) + "\n")
    for key, data in reports.items():
        (out / (key + ".rpt")).write_bytes(data)
    manifest(out / "inputs.sha256", [source, sta / "inputs.sha256", sta / "reports.sha256",
             directed / "row_paths.json", masked / "result.json", out / "map.sdc", Path(__file__)])
    manifest(out / "selection.sha256", [out / "targets.json", sta / "targets.tcl"])
    manifest(out / "reports.sha256", [out / "inputs.sha256", out / "selection.sha256",
             out / "row_paths.json", *sorted(out.glob("*.rpt"))])
    verify(out)
    print("FIXED_IMEM_INPUTS_VERIFIED", len(reports))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("source", "directed", "masked", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    export(*(p.resolve() for p in (args.source, args.directed, args.masked, args.out)))
