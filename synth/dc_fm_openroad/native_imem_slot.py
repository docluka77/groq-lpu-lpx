"""Extract the repeated physical IMEM slot, distribute page select and check the route."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
from native_bank_receipt import digest, require
from native_bank_grt import record

BANK = r"\groq_banked_sram$groq_native_cluster.imem.banks[0].bank"
TOP = "groq_native_slot"
CELL = re.compile(r"^  (\w+_ASAP7_75t_R) (_\d+_) \(\n(.*?)^  \);", re.S | re.M)


def split(src):
    f = src/"groq_native_imem_mapped.v"
    require(digest(f) == "db16698ec1650ee565c70050e8b59eca524454dcda0b97221744bc68271726ab",
            "only the frozen full-depth mapping is supported")
    slot, rest = f.read_text().split("endmodule", 1)
    require(slot.startswith("module "+BANK+" (") and slot.count("fakeram7_2048x39 ") == 64,
            "missing IMEM bank")
    require(rest.count(BANK+" ") == 8 and rest.count("endmodule") == 2 and
            all(rest.count(BANK+rf"  \banks[{n}].bank  (") == 1 for n in range(8)), "missing slot")
    return slot.replace(BANK, TOP, 1)+"endmodule\n", rest


def distribute(v):
    # Work backwards from each data bit. The only nets in more than one
    # 13-bit group must be the four page registers and their complements.
    cells = {}
    for match in CELL.finditer(v):
        pins = dict(re.findall(r"    \.(\w+)\(([^)]+)\)", match[3]))
        y = pins.pop("Y", None)
        if y is None:
            require(match[1].startswith("DFFHQN") and "QN" in pins, "unknown driver")
            continue
        require(y not in cells, "multiple drivers")
        cells[y] = pins
    groups = defaultdict(set)

    def visit(y, group):
        if group not in groups[y]:
            groups[y].add(group)
            for x in cells.get(y, {}).values():
                visit(x, group)
    for bit in range(144):
        visit(f"data_o[{bit}]", bit//13)
    shared = {x for x in groups if len(groups[x]) > 1}
    require(shared == {f"_{n:04d}_" for n in [4,5,6,7,3137,3138,3139,3140]},
            "unexpected page select cut")
    buffers = {}
    loads = Counter()

    def rewrite(match):
        line = match[0]
        if ".Y(" not in line:
            return line
        y, = re.findall(r"\.Y\(([^)]+)\)", line)
        if len(groups.get(y, ())) != 1:
            return line
        group, = groups[y]
        for x in sorted(shared):
            if "("+x+")" in line:
                signal = buffers.setdefault((x, group), f"sel{x}g{group}")
                loads[signal] += line.count("("+x+")")
                line = line.replace("("+x+")", "("+signal+")")
        return line

    updated = CELL.sub(rewrite, v)
    require(len(buffers) == 96 and sum(loads.values()) == 4320 and max(loads.values()) == 112,
            "unexpected buffer population")
    restored = updated
    additions = []
    for (x, group), signal in sorted(buffers.items()):
        require(signal not in v, "buffer name in use")
        restored = restored.replace("("+signal+")", "("+x+")")
        additions.append(f"  wire {signal};\n  BUFx16f_ASAP7_75t_R buf_{signal} (\n"
                         f"    .A({x}),\n    .Y({signal})\n  );\n")
    require(restored == v, "rewiring changed the underlying logic")
    return updated.replace("endmodule", "".join(additions)+"endmodule")


def clock_check(gates):
    # Follow only non-inverting single-input buffers to the primary clock.
    drivers = {}
    for a, y in re.findall(r"^ BUFx\w+_ASAP7_75t_R\s+\S+\s+\(\.A\((\S+?)\),\s+\.Y\((\S+?)\)\);",
                           gates, re.M):
        require(y not in drivers, "multiple clock drivers")
        drivers[y] = a
    ram = re.findall(r"^ fakeram7_2048x39\s+\\(\S+)\s+\((.*?)\);", gates, re.S | re.M)
    expected = {f"hard.depth[{p}].width[{w}].ram" for p in range(16) for w in range(4)}
    require(Counter(n for n, _ in ram) == Counter(expected), "macro inventory")
    clocks = [re.search(r"\.clk\((\S+?)\)", body)[1] for _, body in ram]
    ffs = re.findall(r"^ DFFHQN\w+_ASAP7_75t_R\s+(\S+)\s+\(\.CLK\((\S+?)\)", gates, re.M)
    require(sorted(ffs) == [(f"_{i}_", "select_clk_198") for i in range(6438,6442)],
            "page register clock")
    for clk in clocks + [c for _, c in ffs]:
        seen = set()
        while clk != "clk":
            require(clk not in seen and clk in drivers, "clock polarity or connectivity "+clk)
            seen.add(clk)
            clk = drivers[clk]
    lows = re.findall(r"^ TIELOx1_ASAP7_75t_R\s+\S+\s+\(\.L\((\S+?)\)\);", gates, re.M)
    pins = set()
    used = set()
    for name, body in ram:
        wd = re.search(r"\.wd_in\(\{([^}]+)\}\)", body)[1].split(",")
        require(len(wd) == 39, "word width")
        for b, wire in enumerate(reversed(wd)):
            wire = wire.strip()
            if ".width[3]" in name and b >= 27:
                require(wire in lows and wire not in used, "bad pad")
                pins.add(f"{name}/wd_in[{b}]")
                used.add(wire)
            else:
                require(wire not in lows, "constant payload")
    require(len(lows) == len(used) == 192, "incomplete padding")
    return pins


def finish(root, src, platform):
    slot, rest = split(src)
    require((root/(TOP+"_mapped.v")).read_text() == distribute(slot), "mapping drift")
    result = record(root, platform)
    gates = (root/"routed_netlist.v").read_text()
    pins = clock_check(gates)
    coverage = (root/"setup_coverage.rpt").read_text().splitlines()
    require(coverage[0] == "Warning: There are 192 unconstrained endpoints." and
            Counter(line.strip() for line in coverage[1:]) == Counter(pins), "unclassified endpoints")
    require(result["top"] == TOP and result["period_ns"] == 2 and not any(result["overflow"])
            and not any(result["electrical"].values())
            and all(v["slack_ps"] > 0 and not v["nonpositive_paths"] for v in result["paths"].values()),
            "incomplete slot timing")
    result.update(tie_audit=dict(padding=192, other_unconstrained=0),
                  checked_clock_sinks=dict(page_registers=4, macros=64),
                  original_imem_sha256=digest(src/"groq_native_imem_mapped.v"))
    with (root/"composed.v").open("x") as f:
        f.write(gates+"\n"+rest.replace(BANK+" ", TOP+" "))
    result["sha256"]["composed.v"] = digest(root/"composed.v")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("src", type=Path)
    p.add_argument("root", type=Path)
    p.add_argument("--finish", type=Path, help="ASAP7 platform used to route the extracted slot")
    args = p.parse_args()
    if args.finish:
        finish(args.root, args.src, args.finish)
    else:
        with (args.root/(TOP+"_mapped.v")).open("x") as f:
            f.write(distribute(split(args.src)[0]))
