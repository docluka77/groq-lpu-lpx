#!/usr/bin/env python3
"""Compare directed, pre-placement checks only. Positive delta means more slack."""
import argparse
import hashlib
import json
from pathlib import Path
import re

from check_chip_grt import single
from chip_io import check_map_io, kv_paths
from chip_mxm_paths import validate


def read_run(root):
    header = (root / "inputs.log").read_text().splitlines()
    hashes = {Path(path).name: digest for digest, path in
              (line.split(maxsplit=1) for line in header[4:])}
    netlist = hashes.pop("groq_lpu_chip_top_mapped.v")
    if len(hashes) != 13 or len([n for n in hashes if n.endswith(".lib")]) != 10:
        raise ValueError(f"Incomplete flow or library hashes in {root}")
    sdc = "\n".join(line for line in (root / "map.sdc").read_text().splitlines()
                    if line.strip() and not line.startswith("#"))
    for clk, period in (("core", 1200), ("host_clk", 2400)):
        if float(single(rf"^create_clock -name {clk} -period ([\d.]+)", sdc)) != period:
            raise ValueError("Unexpected clock period")
    replay = header[3].startswith("OpenSTA ")
    log = (root / ("sta.log" if replay else "openroad.log")).read_text()
    if re.search(r"^Error[: ]", log, re.M):
        raise ValueError("Tool reported an error")
    if replay:
        if log.splitlines().count("ASAP7_STANDALONE_STA_DONE") != 1:
            raise ValueError("Incomplete standalone report")
        area = None
    else:
        area = round(float(single(r"^ASAP7_MAP_STA_DONE area_um2=([\d.]+)$", log)), 4)
    targets = (root / "targets.tcl").read_text()
    kv = check_map_io(log, sdc, targets, netlist)
    pc101 = single(r"^set pc101 \[get_pins \{([^}]+)\}\]", targets)
    mxm_pc = set(single(r"^set mxm_pc \[get_pins \{([^}]+)\}\]", targets).split())
    if pc101 not in mxm_pc or len(mxm_pc) != 32:
        raise ValueError("Wrong PC target set")
    paths = dict(validate(root))
    registered = (root / "fetch.json").is_file()
    if registered:
        from chip_fetch_paths import verify
        fetch = verify(root, netlist)
    for corner, scopes in paths.items():
        if kv:
            scopes.update(kv_paths(root, corner))
        for label in ("pc101", "pc", "telemetry"):
            text = (root / f"{corner}_{label}.rpt").read_text()
            if registered and label in ("pc101", "pc") and text.strip() == "No paths found.":
                scopes[label] = dict(start=None, end=None, slack_ps=None, status="DISCONNECTED")
                continue
            if (single(r"^Path Group: (\S+)", text) != "core" or
                    single(r"^Path Type: (\S+)", text) != "max" or
                    single(r"^Corner: (\S+)", text) != corner or
                    "clock network delay (ideal)" not in text):
                raise ValueError("Wrong corner or path type")
            end = single(r"^Endpoint: (\S+)", text)
            if not re.fullmatch(r"csr_prdata_o\[2[4-9]\]", end):
                raise ValueError("Wrong APB endpoint")
            pins = set(text.split())
            if (label == "pc101" and pc101 not in pins) or (label == "pc" and not mxm_pc & pins):
                raise ValueError("Missing PC in directed path")
            slack, status = single(r"^\s*([-\d.]+)\s+slack \((\w+)\)", text)
            scopes[label] = dict(start=single(r"^Startpoint: (\S+)", text),
                                 end=end, slack_ps=float(slack), status=status)
    inputs = dict(openroad=header[3].strip(), flow_and_libs=hashes,
                  sdc_sha256_no_comments=hashlib.sha256(sdc.encode()).hexdigest())
    if replay:
        checks = (root / "checks.sha256").read_text()
        inputs["opensta"] = inputs.pop("openroad").split(maxsplit=1)[1]
        inputs["sta_tcl"] = single(r"^([a-f0-9]{64})  .*/chip_standalone_sta\.tcl$", checks)
    run = dict(mapped_sha256=netlist, area_with_ties_um2=area, paths=paths)
    if registered:
        run["fetch"] = fetch
    return inputs, run


def compare(old, new):
    inputs, base = read_run(old)
    other, candidate = read_run(new)
    if inputs != other:
        raise ValueError("Inconsistent tools, constraints, scripts or Liberty inputs")
    if base["mapped_sha256"] == candidate["mapped_sha256"]:
        raise ValueError("Identical netlists")
    def change(a, b):
        return None if a is None or b is None else round(b - a, 4)
    delta = {c: {k: change(p["slack_ps"], candidate["paths"][c][k]["slack_ps"])
                 for k, p in scope.items()} for c, scope in base["paths"].items()}
    return dict(stage="unplaced, ideal clocks, no interconnect RC or fanout repair",
                inputs=inputs, baseline=base, candidate=candidate, delta_slack_ps=delta)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("baseline", type=Path)
    ap.add_argument("candidate", type=Path)
    args = ap.parse_args()
    print(json.dumps(compare(args.baseline, args.candidate), indent=2))
