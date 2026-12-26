"""Buffer only data-pin loads in a flat Yosys DOT map. No physical wire model."""
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from chip_nim_cone import CELL, PIN
from insert_chip_trees import groups, insert

TOP = b"groq_mxfp8_nvfp4_dot_engine"
PREFIX = b"dot_probe_"


def buffer(raw, dest):
    data = raw.read_bytes()
    if (data.count(b"module ") != 1 or b"module " + TOP + b"(" not in data
            or PREFIX in data or b"endmodule" not in data):
        raise ValueError("Expected one unbuffered DOT module")
    sources = set()
    for hi, name in re.findall(rb"^  input (?:\[(\d+):0\] )?(\w+);", data, re.M):
        if hi:
            sources.update(name + b"[%d]" % i for i in range(int(hi)+1))
        else:
            sources.add(name)
    if len(sources) != 281 or not {b"clk", b"rst_n"} <= sources:
        raise ValueError("Expected the complete 16-lane interface")
    loads = defaultdict(list)
    skip = {b"clk", b"rst_n"}
    count = 0
    for cell in CELL.finditer(data):
        count += 1
        out = b"QN" if cell[1].startswith(b"DFF") else b"Y"
        pins = list(PIN.finditer(data, cell.start(3), cell.end(3)))
        if len(pins) != cell[3].count(b"(") or sum(p[1] == out for p in pins) != 1:
            raise ValueError(f"Unexpected pins at {cell[2]!r}")
        for pin in pins:
            port, net = pin.groups()
            if port == out:
                if net in sources:
                    raise ValueError(f"Duplicate driver {net!r}")
                sources.add(net)
            elif port in (b"CLK", b"RESETN", b"SETN"):
                skip.add(net)
            elif b"'" not in net:
                loads[net].append(pin.span(2))
    if not count or count != data.count(b"_ASAP7_75t_R "):
        raise ValueError("Incomplete mapped cell scan")

    wires, cells, edits, roots = [], [], [], {}
    for net, sinks in sorted(loads.items()):
        if net in skip or len(sinks) < 18:
            continue
        if net not in sources:
            raise ValueError(f"Unsupported root or alias {net!r}")
        widths = [(len(sinks)+15)//16]
        while widths[-1] > 6:
            widths.append((widths[-1]+5)//6)
        parents = [net]
        for level in reversed(range(len(widths))):
            master = b"BUFx10" if level == 0 else b"BUFx5"
            children = []
            for parent, chunk in zip(parents, groups(range(widths[level]), len(parents))):
                if not 1 <= len(chunk) <= 6:
                    raise ValueError("Branch fanout")
                for _ in chunk:
                    idx = str(len(cells)).encode()
                    wire = PREFIX + b"n" + idx
                    children.append(wire)
                    wires.append(b"  wire " + wire + b";\n")
                    cells.append(b"  " + master + b"_ASAP7_75t_R " + PREFIX + b"b" + idx +
                                 b" (\n    .A(" + parent + b"),\n    .Y(" + wire + b")\n  );\n")
            parents = children
        for wire, chunk in zip(parents, groups(sinks, len(parents))):
            if not 1 <= len(chunk) <= 16:
                raise ValueError("Leaf fanout")
            edits.extend((a, b, wire) for a, b in chunk)
        roots[net.decode()] = dict(pins=len(sinks), layers=widths[::-1])
    first = CELL.search(data).start()
    edits.append((first, first, b"".join(wires + cells)))
    insert(data, dest, sorted(edits))
    # Restore every original connection by following the added buffers.
    restored, links = [], {}
    after = dest.read_bytes()
    for m in CELL.finditer(after):
        if m[2].startswith(PREFIX):
            pins = dict(PIN.findall(m[3]))
            if m[1] not in (b"BUFx5", b"BUFx10") or set(pins) != {b"A", b"Y"}:
                raise ValueError("Unexpected buffer")
            links[pins[b"Y"]] = links.get(pins[b"A"], pins[b"A"])
        else:
            restored.append(PIN.sub(lambda p: b"." + p[1] + b"(" + links.get(p[2], p[2]) + b")", m[0]))
    if len(links) != len(cells) or restored != [m[0] for m in CELL.finditer(data)]:
        raise ValueError("Buffer collapse differs from original cells")
    return dict(before=sha256(data).hexdigest(), after=sha256(after).hexdigest(),
                raw_cells=count, inserted=len(cells), roots=roots)


if __name__ == "__main__":
    print(json.dumps(buffer(Path(sys.argv[1]), Path(sys.argv[2])), indent=2))
