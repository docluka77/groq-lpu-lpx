"""Extract and check global-route timing without mixing core, host or reset paths."""
import argparse
import json
import re
from pathlib import Path

from chip_io import KV, check_io_log, check_output_sdc, kv_ports

TOP = "groq_lpu_chip_top"
CORNERS = ("tt", "ss")
DELAYS = ("max", "min")
GROUPS = ("core", "host_clk", "asynchronous")


def single(pattern, text):
    matches = re.findall(pattern, text, re.M)
    if len(matches) != 1:
        raise ValueError("Expected one match for {!r}, got {}".format(pattern, len(matches)))
    return matches[0]


def check_coverage(coverage, netlist):
    """Identify constant endpoints without waivers or extra STA exceptions."""
    lines = coverage.read_text().splitlines()
    if not lines:
        return {"reported": 0, "tied": 0, "unresolved": []}
    count = int(single(r"^Warning: There are (\d+) unconstrained endpoints\.$", lines[0]))
    endpoints = {s.strip() for s in lines[1:] if s.strip()}
    if len(endpoints) != count:
        raise ValueError("Incomplete or unexpected check_setup diagnostics")
    # Accept only a direct, single-hop connection to a physical tie cell.
    candidates = {}
    drivers = set()
    ties = re.compile(r"^ TIE(HI|LO)x1_ASAP7_75t_R \w+ \(\.([HL])\((lpx_tie_\w+)\)\);")
    inst = re.compile(r"^ DFF\w+ (\w+) \(")
    d_pin = re.compile(r"\.D\((lpx_tie_\w+)\)")
    alias = re.compile(r"^ assign (\w+) = (lpx_tie_\w+);")
    pin = None
    with netlist.open() as src:
        for line in src:
            if line.startswith(" TIE"):
                t = ties.match(line)
                if t and (t[1], t[2]) in (("HI", "H"), ("LO", "L")):
                    drivers.add(t[3])
            elif line.startswith(" DFF"):
                m = inst.match(line)
                pin = m[1] + "/D" if m else None
            elif line.startswith(" assign "):
                a = alias.match(line)
                if a and a[1] in endpoints:
                    candidates[a[1]] = a[2]
            if pin and pin in endpoints:
                m = d_pin.search(line)
                if m:
                    candidates[pin] = m[1]
            if ");" in line:
                pin = None
    # Neither handshake output may be waived as a tied endpoint.
    tied = {pin for pin, n in candidates.items() if n in drivers and pin not in KV}
    return {"reported": count, "tied": len(tied),
            "unresolved": sorted(endpoints - tied)}


def read_metrics(log, sdc):
    if "[ERROR" in log or "OPENROAD_DONE top={} tech=asap7".format(TOP) not in log:
        raise ValueError("Incomplete run or OpenROAD error")
    begin = "=== OR_METRICS_BEGIN top={} tech=asap7 ".format(TOP)
    if log.count(begin) != 1 or log.count("=== OR_METRICS_END") != 1:
        raise ValueError("Missing or duplicate metrics section")
    report = log.split(begin)[1].split("=== OR_METRICS_END ===")[0]
    data = {}
    data["period_ps"] = {}
    for clk in ("core", "host_clk"):
        pattern = r"^create_clock -name " + clk + r" -period ([\d.]+) "
        data["period_ps"][clk] = float(single(pattern, sdc))
        if "set_propagated_clock [get_clocks {" + clk + "}]" not in sdc:
            raise ValueError("Missing propagated clock " + clk)
    if data["period_ps"] != {"core": 1200, "host_clk": 2400}:
        raise ValueError("Unexpected chip clocks")
    if not re.search(r"^set_clock_groups .*?-asynchronous ", sdc, re.M):
        raise ValueError("Missing asynchronous clock groups")
    inputs = {"s_axis_tvalid", "s_axis_tlast"}
    for bus, size in (("tdata", 128), ("tkeep", 16), ("tuser", 2)):
        inputs.update("s_axis_{}[{}]".format(bus, i) for i in range(size))
    axis = [line for line in sdc.splitlines() if line.startswith(("set_input_delay ", "set_output_delay "))
            and "[get_ports {s_axis_t" in line]
    ports = [(line.split()[0], single(r"get_ports \{([^}]+)\}", line)) for line in axis]
    expected_ports = {("set_input_delay", name) for name in inputs}
    expected_ports.add(("set_output_delay", "s_axis_tready"))
    data["axis_io_constrained_to_host"] = (
        len(ports) == len(expected_ports) and set(ports) == expected_ports
        and all("[get_clocks {host_clk}]" in x and float(x.split()[1]) == 240 for x in axis))
    data["grt_overflow"] = list(map(int, single(
        r"^Total\s+.*?%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$", log)))
    data["design_area_um2"] = float(single(r"Design area ([\d.]+) u", report))
    data["die_side_um"] = float(single(r"die_side_um=([\d.]+) ", report))
    data["wirelength_um"] = int(single(r"Total wirelength: (\d+) um", log))
    data["tt_vectorless_power_mw"] = round(1000 * float(single(
        r"^Total\s+\S+\s+\S+\s+\S+\s+(\S+)\s+100\.0%", report)), 6)
    data["tns_ps"] = float(single(r"^tns ([-\d.]+)", report))
    # Supplemental single-port probes are not the group worst path.
    timed = report.split("--- emerg_throttle_o")[0]
    paths = {}
    for chunk in timed.split("Startpoint: ")[1:]:
        group = single(r"^Path Group: (\S+)", chunk)
        delay = single(r"^Path Type: (\S+)", chunk)
        corner = single(r"^Corner: (\S+)", chunk)
        value, status = single(r"^\s*([-\d.]+)\s+slack \((\w+)\)", chunk)
        key = (corner, delay, group)
        if key in paths:
            raise ValueError("Duplicate path group " + repr(key))
        paths[key] = dict(slack_ps=float(value), status=status, start=chunk.split()[0],
                          end=single(r"^Endpoint: (\S+)", chunk))
    expected = {(c, d, g) for c in CORNERS for d in DELAYS for g in GROUPS}
    if set(paths) != expected:
        raise ValueError("Unexpected timing groups " + repr(set(paths) ^ expected))
    data["paths"] = {c: {d: {g: paths[c, d, g] for g in GROUPS} for d in DELAYS} for c in CORNERS}
    counts = re.findall(r"^ASAP7_NONPOSITIVE corner=(\w+) delay=(\w+) count=(\d+) group_limit=(\d+)", log, re.M)
    if counts:
        if len(counts) != 4 or {(c, d) for c, d, n, lim in counts} != {(c, d) for c in CORNERS for d in DELAYS}:
            raise ValueError("Incomplete endpoint audit")
        data["nonpositive_path_counts"] = {c + "_" + d: int(n) for c, d, n, lim in counts}
        data["per_group_search_limit"] = min(int(lim) for c, d, n, lim in counts)
    data["grt_timing_pass"] = bool(
        counts and all(int(n) == 0 for c, d, n, lim in counts)
        and all(p["status"] == "MET" and p["slack_ps"] >= 0 for p in paths.values())
        and data["tns_ps"] == 0 and not any(data["grt_overflow"])
        and data["axis_io_constrained_to_host"])
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("sdc", type=Path)
    args = parser.parse_args()
    directory = args.log.parent
    log, sdc = args.log.read_text(), args.sdc.read_text()
    # Replayed ECO checkpoints do not print ASAP7_IO. Use the exported
    # top port list, independent of the SDC, in both fresh and replayed runs.
    with (directory / "routed_netlist.v").open("rb") as netlist:
        kv = kv_ports(netlist.read(262144))
    if "ASAP7_IO" in log:
        check_io_log(log, kv)
    check_output_sdc(sdc, kv)
    result = read_metrics(log, sdc)
    if kv:
        result["kv_outputs_constrained_to_core"] = list(KV)
    coverage = directory / "setup_coverage.rpt"
    if coverage.exists():
        result["coverage"] = check_coverage(coverage, directory / "routed_netlist.v")
        if result["coverage"]["unresolved"]:
            result["grt_timing_pass"] = False
    else:
        result["grt_timing_pass"] = False
    limits = directory / "limits.rpt"
    if limits.exists():
        violations = {"max slew": 0, "max capacitance": 0}
        group = None
        for line in limits.read_text().splitlines():
            if line.strip().startswith("max "):
                group = line.strip()
            if "(VIOLATED)" in line:
                violations[group] += 1
        result["electrical_violations"] = violations
    result["grt_electrical_pass"] = limits.is_file() and not any(violations.values())
    # A positive hold result is useful even with open max paths. The
    # overall gate still requires both delay types and electrical limits.
    result["min_delay_pass"] = bool(
        result.get("coverage", {}).get("unresolved") == []
        and result["axis_io_constrained_to_host"] and not any(result["grt_overflow"])
        and all(result.get("nonpositive_path_counts", {}).get(c + "_min") == 0 for c in CORNERS)
        and all(p["status"] == "MET" and p["slack_ps"] > 0
                for c in CORNERS for p in result["paths"][c]["min"].values()))
    print(json.dumps(result, indent=2))
    if not (result["grt_timing_pass"] and result["grt_electrical_pass"]):
        raise SystemExit(2)
