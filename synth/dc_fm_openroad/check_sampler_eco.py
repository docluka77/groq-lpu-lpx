"""Validate both fresh global routes. Report electrical limits separately."""
import hashlib
import json
import re
import sys
from pathlib import Path


def metrics(directory, check_limits=False):
    log = (directory / "openroad.log").read_text()
    if not re.search(r"^ECO_DONE$", log, re.M) or "[ERROR" in log:
        raise ValueError("Incomplete OpenROAD run")
    data = {}
    for corner in ("tt", "ss"):
        for delay, label in (("max", "setup"), ("min", "hold")):
            marker = "COUNT final_{}_{} ".format(corner, delay)
            if log.count(marker) != 1:
                raise ValueError("Missing or duplicate " + marker)
            section = log.split(marker)[1].split("COUNT ")[0]
            slack = re.search(r"^\s*([-\d.]+)\s+slack \((\w+)\)", section, re.M)
            if (section.splitlines()[0] != "0" or not slack or
                    slack.group(2) != "MET" or float(slack.group(1)) < 0 or
                    "Corner: " + corner not in section or "Path Type: " + delay not in section):
                raise ValueError("Failed timing check " + marker)
            data.setdefault(corner, {})[label + "_slack_ps"] = float(slack.group(1))
    overflow = re.findall(r"^Total\s+.*?%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$", log, re.M)
    if overflow != [("0", "0", "0")]:
        raise ValueError("Missing or nonzero routing overflow")
    data["grt_overflow"] = [0, 0, 0]
    if "eco_clk_target/Y" not in log or "tns 0.0000" not in log:
        raise ValueError("Clock or timing report is incomplete")
    data["design_area_um2"] = int(re.search(r"Design area (\d+) u", log).group(1))
    data["wirelength_um"] = int(re.search(r"Total wirelength: (\d+) um", log).group(1))
    power = re.search(r"^Total\s+\S+\s+\S+\s+\S+\s+(\S+)\s+100\.0%", log, re.M)
    data["tt_vectorless_power_mw"] = round(float(power.group(1)) * 1000, 6)
    limits = (directory / "limits.rpt").read_text()
    data["electrical_violations"] = {"max slew": 0, "max capacitance": 0}
    group = None
    for line in limits.splitlines():
        if line.strip().startswith("max "):
            group = line.strip()
        if "(VIOLATED)" in line:
            data["electrical_violations"][group] += 1
    if check_limits:
        if any(data["electrical_violations"].values()):
            raise ValueError("Unresolved slew or capacitance")
        for corner in ("tt", "ss"):
            if (directory / ("limits_" + corner + ".rpt")).read_text().strip():
                raise ValueError("Electrical violations in " + corner)
            worst = (directory / ("worst_" + corner + ".rpt")).read_text()
            entries = re.findall(r"^max (slew|capacitance)\n[\s\S]*?\s+([-\d.]+) \((\w+)\)", worst, re.M)
            if [e[0] for e in entries] != ["slew", "capacitance"]:
                raise ValueError("Missing worst slew/capacitance " + corner)
            for kind, slack, state in entries:
                if state != "MET" or float(slack) < 0:
                    raise ValueError("Violation in " + corner)
                data[corner][kind + "_slack_" + ("ps" if kind == "slew" else "ff")] = float(slack)
    netlist = (directory / "routed_netlist.v").read_bytes()
    data["netlist_sha256"] = hashlib.sha256(netlist).hexdigest()
    for cell, expected in (("TIEHI", 420), ("TIELO", 34)):
        count = netlist.count((cell + "x1_ASAP7_75t_R ").encode())
        if count != expected:
            raise ValueError("Incorrect count of " + cell)
        data[cell] = count
    return data


if __name__ == "__main__":
    strict = sys.argv[1:2] == ["--check-limits"]
    first, second = map(Path, sys.argv[2:] if strict else sys.argv[1:])
    if first.resolve() == second.resolve():
        raise ValueError("Independent replay required")
    result = metrics(first, strict)
    if result != metrics(second, strict):
        raise ValueError("Global-route replay mismatch")
    print(json.dumps(result, indent=2))
