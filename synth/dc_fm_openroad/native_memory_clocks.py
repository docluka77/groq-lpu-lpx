"""Check the non-inverting clock paths in a flat OpenROAD memory export."""
import json
import re
import sys
from collections import Counter
from pathlib import Path

from native_bank_receipt import require


def trace(gates, registers, macros):
    # Accept the OpenROAD named-pin form only. A dangling input must never
    # be interpreted as a clock source, even when the output net exists.
    sources = {}
    sinks = {}
    for match in re.finditer(r"^ (\w+)\s+(\S+)\s+\((.*?)\);", gates, re.M | re.S):
        cell, name, pins = match.groups()
        if cell.startswith("BUFx") and cell.endswith("_ASAP7_75t_R"):
            outputs = re.findall(r"\.Y\((\S+?)\)", pins)
            if not outputs:
                continue
            net, = outputs
            require(net not in sources and net != "clk", "duplicate source " + net)
            sources[net] = re.findall(r"\.A\((\S+?)\)", pins)
        elif cell.startswith("DFF") or cell == "fakeram7_2048x39":
            port = "clk" if cell == "fakeram7_2048x39" else "CLK"
            inputs = re.findall(r"\." + port + r"\((\S+?)\)", pins)
            require(len(inputs) == 1 and name not in sinks, "missing clock or duplicate " + name)
            sinks[name] = (port, inputs[0])
    types = Counter(kind for kind, _ in sinks.values())
    require(types["CLK"] == registers and types["clk"] == macros, "wrong inventory " + str(types))
    depth = Counter()
    used = set()
    for name, (_, net) in sinks.items():
        visited = set()
        while net != "clk":
            require(net not in visited and len(sources.get(net, ())) == 1,
                    f"broken or cyclic clock at {name} via {net}")
            visited.add(net)
            net = sources[net][0]
        used.update(visited)
        depth[len(visited)] += 1
    return dict(registers=registers, macros=macros, buffers_on_clock_paths=len(used),
                depth_histogram=dict(sorted(depth.items())))


if __name__ == "__main__":
    file, dff, ram = sys.argv[1:]
    print(json.dumps(trace(Path(file).read_text(), int(dff), int(ram)), indent=2))
