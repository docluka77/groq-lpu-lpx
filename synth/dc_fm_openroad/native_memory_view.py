"""Validate generated GRT interface models against layout, SDC and each other."""
import json
from collections import Counter
from pathlib import Path
import re
import sys

from native_bank_grt import file_hash
from native_bank_receipt import require, single


def parse(path, layout):
    s = path.read_text()
    require(not re.search(r"\b(?:nan|inf)\b", s, re.I), "nonfinite delay")
    ports = {}
    arcs = Counter()
    for key, body in re.findall(r'^    pin\("([^"]+)"\) \{(.*?)^    \}', s, re.M | re.S):
        require(key not in ports, "duplicate Liberty pin " + key)
        ports[key] = single(r"direction : (\w+);", body)
        groups = body.split("timing() {")[1:]
        for arc in groups:
            kind = single(r"timing_type : (\w+);", arc)
            refs = re.findall(r'related_pin : "([^"]+)";', arc)
            if key == "clk":
                require(not refs and kind in ("min_clock_tree_path", "max_clock_tree_path"), key)
                source = ""
            else:
                source, = refs
                require(layout.get(source) == "input", source)
                if kind == "combinational":
                    require(ports[key] == "output" and source != "clk", key)
                else:
                    allowed = ("setup_rising", "hold_rising") if ports[key] == "input" else ("rising_edge",)
                    require(source == "clk" and kind in allowed, key)
            require("values(" in arc, "empty timing table")
            arcs[key, source, kind] += 1
    require(layout == ports, "LEF/Liberty pin mismatch")
    require(arcs["clk", "", "min_clock_tree_path"] == arcs["clk", "", "max_clock_tree_path"] == 1,
            "incomplete clock")
    used = {v for k, r, _ in arcs for v in (k, r)}
    for key in ports:
        require(key == "rst_n" or key in used, "pin lacks any arc " + key)
        require(arcs[key, "clk", "setup_rising"] == arcs[key, "clk", "hold_rising"],
                "incomplete input constraints " + key)
    return arcs


def check(run):
    route = json.loads((run/"route.json").read_text())
    top = route["top"]
    require(route["period_ns"] in (2.00,2.25) and
            all(p["slack_ps"] > 0 and not p["nonpositive_paths"] for p in route["paths"].values()) and
            not any(route["overflow"]) and not any(route["electrical"].values()), "GRT failure")
    layout = {}
    lef = run/(top+".lef")
    s = lef.read_text()
    require(single(r"^MACRO (\w+)$", s) == top, "different block")
    for name, direction in re.findall(r"^  PIN (\S+)\n(?:    USE (?:GROUND|POWER) ;\n)?    DIRECTION (\w+) ;", s, re.M):
        require(name not in layout, "duplicate LEF pin")
        layout[name] = direction.lower()
    require(len(layout) == s.count("\n  PIN "), "unparsed port")
    for pin in ("VDD", "VSS"):
        require(layout.pop(pin) == "inout", pin)
    sdc = (run/"global.sdc").read_text()
    require("set_case_analysis 1 [get_ports {rst_n}]" in sdc and
            ("create_clock -name core -period %.4f " % (route["period_ns"]*1000)) in sdc, "clock/reset drift")
    for direction in ("input", "output"):
        ports = {k for k in layout if layout[k] == direction} - {"clk", "rst_n"}
        matches = re.findall(r"^set_"+direction+r"_delay 200\.0000 .*get_ports \{(\S+)\}\]", sdc, re.M)
        require(len(matches) == len(ports) and set(matches) == ports, "I/O delay coverage")
    tt, ss = (run/(top+"_"+corner+".lib") for corner in ("tt", "ss"))
    arcs = parse(tt, layout)
    require(arcs == parse(ss, layout), "TT/SS arc mismatch")
    return dict(pins=Counter(layout.values()), power_pins=2, power_grid="no PDN in this abstract",
                reset="functional mode, rst_n held high", arcs=Counter(k[2] for k in arcs.elements()),
                sha256={p.name: file_hash(p) for p in (lef, tt, ss)})


if __name__ == "__main__":
    print(json.dumps(check(Path(sys.argv[1])), indent=2))
