"""Run the same IMEM row and FIFO launch searches before/after a buffer ECO."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess

from check_chip_groups import check, check_worst, read_points
from group_chip_slacks import registers, require

FLOW = Path(__file__).resolve().parent
CORNERS = ("tt", "ss")
SIDES = ("w", "e", "unnamed")


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def verify(root):
    for label in ("inputs", "reports"):
        subprocess.run(["sha256sum", "--quiet", "-c", label + ".sha256"], cwd=root, check=True)


def get_pins(rows):
    pins = {}
    for label, suffixes in (("row", SIDES), ("fifo", ("from_fifo2",))):
        starts = {(rows[c + "_" + s]["start"], rows[c + "_" + s]["launch"])
                  for c in CORNERS for s in suffixes}
        require(len(starts) == 1, "Expected one launch for " + label)
        pin, launch = starts.pop()
        require(re.fullmatch(r"_\d+_/QN", pin) and
                (".row_hit" if label == "row" else ".rd_bin_") in launch, "Wrong launch")
        pins[label] = pin, launch
    return pins


def compare(old, new):
    require(old.keys() == new.keys(), "Endpoint sets differ")
    delta = [round(new[p][1] - v[1], 4) for p, v in old.items()]
    return dict(gain=sum(x > 0 for x in delta), loss=sum(x < 0 for x in delta),
                fixed=sum(v[1] < 0 <= new[p][1] for p, v in old.items()),
                newly_failing=sum(new[p][1] < 0 <= v[1] for p, v in old.items()),
                min_ps=min(delta), max_ps=max(delta))


def run(chip, folder, pins, rows):
    groups = chip / "groups"
    verify(groups)
    stats = check(groups)
    require(stats == json.loads((groups / "groups.json").read_text()), "STA summaries disagree")
    netlist = chip / "trees/groq_lpu_chip_top_mapped.v"
    names = registers(netlist, stats["mapped_sha256"])
    for pin, launch in pins.values():
        require(names[pin[:-3]] == launch, "Launch label changed")
    libs = Path(os.environ["ASAP7_PDK"]) / "lib_unpacked"
    libpaths = [p for c in CORNERS for p in sorted(libs.glob(f"*_RVT_{c.upper()}_nldm*.lib"))]
    require(len(libpaths) == 10 and all(digest(p) == stats["inputs"][p.name] for p in libpaths),
            "Liberty set changed")
    folder.mkdir()
    tmp = folder / "tmp"
    tmp.mkdir()
    (folder / "map.sdc").write_bytes((groups / "map.sdc").read_bytes())
    with (folder / "targets.tcl").open("x") as out:
        for c in CORNERS:
            for key, (pin, _) in pins.items():
                # This existing procedure takes any core source cell.
                print("fifo_paths", c, pin[:-3], c + "_" + key, file=out)
            for side in SIDES:
                suffix = c + "_" + side
                end = rows[suffix]["end"]
                require(re.fullmatch(r"_\d+_/D", end), "Invalid endpoint")
                print("row_path", c, pins["row"][0][:-3], end, suffix + ".rpt", file=out)
    script = FLOW / "row_grant_sta.tcl"
    files = [netlist, groups / "groups.json", script, Path(__file__).resolve(),
             folder / "map.sdc", folder / "targets.tcl", *libpaths]
    with (folder / "inputs.sha256").open("x") as out:
        for path in files:
            print(digest(path), path, sep="  ", file=out)
    env = dict(os.environ, OR_NETLIST=str(netlist), OR_ASAP7_PDK=os.environ["ASAP7_PDK"],
               TMPDIR=str(tmp), TMP=str(tmp), TEMP=str(tmp))
    with (folder / "sta.log").open("xb") as log:
        subprocess.run(["sta", "-no_init", "-threads", "1", "-exit", script], cwd=folder,
                       check=True, env=env, stdout=log, stderr=subprocess.STDOUT)
    data = (folder / "sta.log").read_text()
    require(data.splitlines().count("ROW_GRANT_STA_DONE") == 1 and not re.search("^Error[: ]", data, re.M),
            "Incomplete directed run")
    result, points = {}, {}
    for c in CORNERS:
        for key, (pin, _) in pins.items():
            stem = c + "_" + key
            table = folder / (stem + "_endpoints.rpt")
            with table.open() as lines:
                entries = read_points(lines)
            require({a for a, _ in entries.values()} == {pin}, "Wrong source in table")
            text = (folder / (stem + ".rpt")).read_text()
            summary = check_worst(text, c, "core", "max", entries)
            require(summary["start"] + "/QN" == pin, "Wrong source in detail")
            summary["table_sha256"] = digest(table)
            result[stem], points[stem] = summary, entries
        for side in SIDES:
            key = c + "_" + side
            end = rows[key]["end"]
            text = (folder / (key + ".rpt")).read_text()
            path = check_worst(text, c, "core", "max", {end: points[c + "_row"][end]})
            require(path["start"] + "/QN" == pins["row"][0] and path["end"] + "/D" == end,
                    "Fixed path changed terminals")
            result[key] = path["worst_ps"]
    with (folder / "reports.sha256").open("x") as out:
        for path in [folder / "inputs.sha256", folder / "sta.log", *sorted(folder.glob("*.rpt"))]:
            print(digest(path), path.name, sep="  ", file=out)
    verify(folder)
    result["reports_sha256"] = digest(folder / "reports.sha256")
    result["map_sha256"] = stats["mapped_sha256"]
    return result, points


def audit(before, after, directed, out):
    verify(directed)
    receipt = json.loads((after / "trees/bypass.json").read_text())
    require((directed / "inputs.sha256").read_text().split()[0] == receipt["input_sha256"],
            "Wrong baseline")
    require((before / "groups/map.sdc").read_bytes() == (after / "groups/map.sdc").read_bytes()
            == (directed / "map.sdc").read_bytes(), "SDC changed")
    rows = json.loads((directed / "row_paths.json").read_text())
    pins = get_pins(rows)
    out.mkdir()
    a, old = run(before, out / "before", pins, rows)
    b, new = run(after, out / "after", pins, rows)
    require(a["map_sha256"] == receipt["input_sha256"] and
            b["map_sha256"] == receipt["mapped_sha256"], "Candidate chain broken")
    for c in CORNERS:
        for side in SIDES:
            key = c + "_" + side
            require(abs(a[key] - rows[key]["detail_slack_ps"]) <= .02, "Original path not reproduced")
    result = dict(launch=pins, before=a, after=b, changes={k: compare(old[k], new[k]) for k in old})
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("before", "after", "directed", "out"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    result = audit(*(p.resolve() for p in (args.before, args.after, args.directed, args.out)))
    print("FIXED_GRANT_PASS", result["changes"])
