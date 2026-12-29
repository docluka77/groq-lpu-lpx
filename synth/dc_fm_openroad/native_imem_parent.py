"""Check the extracted 8-slot IMEM, same-process timing views and routed composition."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

from native_bank_grt import record
from native_bank_receipt import digest, require, single
from native_imem_slot import BANK, TOP, split, distribute, clock_check


def check_lib(text, c):
    require(text.startswith(f"library (native_slot_{c}) {{") and
            re.findall(r'  cell \("(.+?)"\)', text) == [TOP] and
            re.search(r'time_unit\s+:\s+"1ps";', text), "wrong timing library")
    inputs = {"en_i", "we_i"} | {f"{bus}[{i}]" for bus, n in (("data_i", 144), ("addr_i", 15))
                                  for i in range(n)}
    outputs = {f"data_o[{i}]" for i in range(144)}
    sections = re.split(r'^    pin\("([^"]+)"\) \{', text, flags=re.M)
    require(Counter(sections[1::2]) == Counter(inputs | outputs | {"clk"}), "pin inventory")
    for name, body in zip(sections[1::2], sections[2::2]):
        body = body.split("\n    }", 1)[0]
        types = ["min_clock_tree_path", "max_clock_tree_path"] if name == "clk" else (
            ["setup_rising", "hold_rising"] if name in inputs else ["rising_edge"])
        direction = "output" if name in outputs else "input"
        require(f"direction : {direction};" in body and
                Counter(re.findall(r"timing_type : (\w+);", body)) == Counter(types) and
                re.findall(r'related_pin : "(.*?)";', body) ==
                ([] if name == "clk" else ["clk"]*len(types)), "bad arcs "+name)
    require(not re.search(r"\b(nan|inf)\b", text, re.I), "nonfinite values")


def check_slot(src, slot, pdk):
    raw, rest = split(src)
    require((slot/(TOP+"_mapped.v")).read_text() == distribute(raw), "different slot mapping")
    coverage = clock_check((slot/"routed_netlist.v").read_text())
    require(Counter(coverage) == Counter(s.strip() for s in
            (slot/"setup_coverage.rpt").read_text().splitlines()[1:]), "slot coverage")
    result = record(slot, pdk)
    require(result["top"] == TOP and result["period_ns"] == 2 and not any(result["overflow"])
            and not any(result["electrical"].values()) and
            all(v["slack_ps"] > 0 and not v["nonpositive_paths"] for v in result["paths"].values()),
            "slot has open timing")
    log = (slot/"openroad.log").read_text()
    require(log.count("SLOT_ABSTRACT_DONE") == 1 and "GRT-0008" not in log and
            log.index("OPENROAD_DONE") < log.index("SLOT_ABSTRACT_DONE"), "slot export stage")
    lef = (slot/"slot.lef").read_text()
    require(f"MACRO {TOP}\n" in lef and "SIZE 891 BY 389.88 ;" in lef and
            lef.count("\n  PIN ") == 308, "slot physical view")
    for c in ("tt", "ss"):
        check_lib((slot/f"slot_{c}.lib").read_text(), c)
        for delay, tag in [("max", "setup"), ("min", "hold")]:
            check = (slot/f"{c}_rc_{delay}.rpt").read_text()
            slack = float(single(r"^\s*([\d.-]+)\s+slack \(MET\)", check))
            require(slack == result["paths"][c+"_"+tag]["slack_ps"], "slot RC changed")
    return result, rest.replace(BANK+" ", TOP+" ")


def check_clocks(gates, nreg=952):
    drivers = {}
    for a, y in re.findall(r"^ BUFx\w+_ASAP7_75t_R\s+\S+\s+\(\.A\((\S+?)\),\s+\.Y\((\S+?)\)\);",
                           gates, re.M):
        require(y not in drivers, "multiple clock drivers")
        drivers[y] = a
    banks = re.findall(r"^ groq_native_slot\s+\\(\S+)\s+\((.*?)\);", gates, re.S | re.M)
    require(Counter(n for n, _ in banks) == Counter(f"banks[{i}].bank" for i in range(8)),
            "incomplete or repeated bank")
    clocks = []
    for name, body in banks:
        clocks.append(single(r"\.clk\((\S+?)\)", body))
        for bus, n in [("addr_i", 15), ("data_i", 144), ("data_o", 144)]:
            words = single(r"\."+bus+r"\(\{([^}]+)\}\)", body).split(",")
            require(len(words) == n and all(w.strip() for w in words), name+"/"+bus)
    regs = re.findall(r"^ DFF\w+_ASAP7_75t_R\s+\S+\s+\((.*?)\);", gates, re.S | re.M)
    require(len(regs) == nreg, "register count")
    clocks.extend(single(r"\.CLK\((\S+?)\)", body) for body in regs)
    for clk in clocks:
        seen = set()
        while clk != "clk":
            require(clk in drivers and clk not in seen, "clock tree polarity or connectivity "+clk)
            seen.add(clk)
            clk = drivers[clk]


def check_prefetch_constants(out, gates):
    # Every legal control opcode has a zero MSB. The response-valid
    # pipeline samples one on the first edge after reset.
    lines = (out/"setup_coverage.rpt").read_text().splitlines()
    require(lines[:1] == ["Warning: There are 9 unconstrained endpoints."], "coverage count")
    mapped = (out/"parent.v").read_text()
    tied = {}
    for kind, pin, net in re.findall(
            r"^ TIE(LO|HI)x1_ASAP7_75t_R \S+ \(\.([LH])\((\w+)\)\);",gates,re.M):
        require(kind[0]==pin and net not in tied, "tie ambiguity")
        tied[net] = int(pin=="H")
    expected = {}
    for i in range(8):
        port = f"slots_o[{144*i+139}]"
        (inst, net), = re.findall(r"^ BUFx\w+_ASAP7_75t_R (\S+) \(\.A\((\w+)\),\s+\.Y\("+
                               re.escape(port)+r"\)\);",gates,re.M)
        require(tied.get(net)==0 and
                re.search(r"^  BUFx\w+_ASAP7_75t_R "+re.escape(inst)+
                          r" \(\s+\.A\(1'h0\),\s+\.Y\("+re.escape(port)+r"\)\s+\);", mapped,re.M),
                "lost constant on "+port)
        expected[port] = [net, 0]
    flop = single(r"^  (\w+)/D$", "\n".join(lines))
    net = single(r"^ DFFASRHQNx1_ASAP7_75t_R "+re.escape(flop)+
                 r" \(\.CLK\(\w+\),\s+\.D\((\w+)\),",gates)
    require(tied.get(net)==1 and re.search(
        r"^  DFFASRHQNx1_ASAP7_75t_R "+re.escape(flop)+r" \(\s+\.CLK\(clk\),\s+\.D\(1'h1\),",
        mapped,re.M), "missing response tie")
    expected[flop+"/D"] = [net, 1]
    require(len({net for net,_ in expected.values()})==9 and
            Counter(row.strip() for row in lines[1:])==Counter(expected.keys()),"unclassified endpoint")
    return expected


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for arg in ("source", "slot", "pdk", "out"):
        p.add_argument(arg, type=Path)
    p.add_argument("--finish", action="store_true")
    p.add_argument("--prefetch-map", type=Path)
    args = p.parse_args()
    slot, out = args.slot, args.out
    child, parent = check_slot(args.source, slot, args.pdk)
    nreg = 952
    if args.prefetch_map:
        parent = (args.prefetch_map/"parent.v").read_text()
        nreg = 1217
        require(parent.count("  groq_native_slot ") == 8 and
                len(re.findall(r"^  DFF",parent,re.M)) == nreg and
                "  assign " not in parent, "prefetch map")
    views = ("slot.lef", "slot_tt.lib", "slot_ss.lib")
    for view in views:
        require(digest(slot/view) == digest(out/view), "stale view "+view)
    if not args.finish:
        with (out/"parent.v").open("x") as f:
            f.write(parent)
        return
    require((out/"parent.v").read_text() == parent, "different parent")
    result = record(out, args.pdk, slot_parent=True)
    gates = (out/"routed_netlist.v").read_text()
    check_clocks(gates, nreg)
    if args.prefetch_map and result["coverage_lines"]:
        result["constant_endpoints"] = check_prefetch_constants(out,gates)
    else:
        require(not result["coverage_lines"], "unknown endpoints")
    require(not any(result["overflow"])
            and result["period_ns"] == 2, "routing or STA coverage")
    counts = {}
    for stage in ["legal", "relegal", "post_cts"]:
        run = out.parent/stage
        geom = (run/"geometry.log").read_text()
        n = int(single(r"^IMEM_GEOMETRY_OK 6560 8 (\d+)$", geom))
        cells = [line.split() for line in (run/"cells.tsv").read_text().splitlines()]
        require(len(cells) == n+8 and len({v[0] for v in cells}) == n+8, "missing instances")
        require(sum(v[-1] == TOP for v in cells) == 8, "lost physical slot")
        require((run/"openroad.log").read_text().count(f"IMEM_DUMP 6560 {n+8}\n") == 1,
                "wrong geometry snapshot")
        counts[stage] = n
    nlegal = counts["legal"]
    require((nlegal >= 6589 if args.prefetch_map else nlegal == 23038) and counts["post_cts"] > counts["relegal"] > counts["legal"],
            "repair or CTS skipped")
    require(sum(line.startswith(" ") and "_ASAP7_75t_R " in line
                for line in gates.splitlines()) == counts["post_cts"], "routed cell count")
    result["standard_cells"] = counts
    result["stage_warnings"] = {}
    for stage in ("dump", "legal", "repair", "relegal", "clock", "post_cts"):
        text = (out.parent/stage/"openroad.log").read_text()
        require("[ERROR" not in text, stage+" OpenROAD error")
        result["stage_warnings"][stage] = dict(Counter(re.findall(r"^\[WARNING ([^\]]+)\]", text, re.M)))
    with (out/"composed.v").open("x") as f:
        f.write((slot/"routed_netlist.v").read_text()+"\n"+gates)
    result.update(macro_type=TOP, expanded_sram=512, clock_sinks={"slots":8, "registers":nreg},
                  slot_paths=child["paths"], slots_share_one_layout=True,
                  slot_routed_sha256=digest(slot/"routed_netlist.v"),
                  original_sha256=digest(args.source/"groq_native_imem_mapped.v"))
    result["sha256"].update({k:digest(out/k) for k in (*views, "composed.v")})
    if args.prefetch_map:
        result.update(prefetch_parent_sha256=digest(args.prefetch_map/"parent.v"),
                      slot_source_sha256=result.pop("original_sha256"))
    print(json.dumps(result, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
