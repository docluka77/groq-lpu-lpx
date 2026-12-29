"""Audit the standalone rows view before any reuse in a parent floorplan."""
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

from native_bank_grt import file_hash, require, single
from native_memory_clocks import trace
from native_memory_view import parse


def check(root):
    for receipt in ("inputs.sha256", "sources.sha256"):
        subprocess.run(["sha256sum", "--quiet", "-c", receipt], cwd=root, check=True)
    log=(root/"openroad.log").read_text()
    require("ROWS_VIEWS_DONE" in log and "OPENROAD_DONE top=groq_native_rows tech=asap7" in log and
            not re.search(r"^\[ERROR",log,re.M),"OpenROAD did not complete")
    timing=log.split("=== OR_METRICS_BEGIN ")[1].split("=== OR_METRICS_END")[0]
    side=float(single(r"die_side_um=([.\d]+) period_ns=2\.00? ===",timing))
    paths={}
    for c in ("tt","ss"):
        report=timing.split("--- Corner "+c.upper()+" (")[1].split("--- Corner")[0]
        pair=re.findall(r"^\s*([\d.-]+)\s+slack \((MET|VIOLATED)\)",report,re.M)
        require(len(pair)==2, "missing slack")
        for (slack, status), d, k in zip(pair, ("max","min"), ("setup","hold")):
            n=int(single(rf"^ASAP7_NONPOSITIVE corner={c} delay={d} count=(\d+) group_limit=100000$",log))
            require((float(slack)>0)==(n==0) and (status=="MET")== (float(slack)>=0), "slack/count mismatch")
            require((root/f"{c}_{d}.rpt").stat().st_size>0,"empty report")
            paths[c+"_"+k]=dict(slack_ps=float(slack),nonpositive_paths=n)
    overflow=list(map(int,single(r"^Total\s+.*?%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$",log)))
    require(not (root/"setup_coverage.rpt").read_text().strip(), "coverage")
    elec={"max slew":0, "max capacitance":0}
    for line in (root/"limits.rpt").read_text().splitlines():
        if line.strip().startswith("max "):
            group=line.strip()
        if "(VIOLATED)" in line:
            elec[group]+=1
    layout={}
    lef=(root/"rows.lef").read_text()
    require(single(r"^MACRO (\w+)$",lef)=="groq_native_rows","wrong macro")
    for pin, direction in re.findall(r"^  PIN (\S+)\n(?:    USE (?:GROUND|POWER) ;\n)?    DIRECTION (\w+) ;",lef,re.M):
        require(pin not in layout,"duplicate "+pin)
        layout[pin]=direction.lower()
    require(len(layout)==lef.count("\n  PIN "),"missing LEF pin")
    for pg in ("VDD","VSS"):
        require(layout.pop(pg)=="inout",pg)
    expected={"clk":"input"}
    for bus,width in (("mask_i",16),("rd_i",4),("wr_i",4),("data_i",512),("data_o",512)):
        expected.update({f"{bus}[{i}]":"output" if bus=="data_o" else "input" for i in range(width)})
    require(expected==layout,"unexpected pin set")
    sdc=(root/"global.sdc").read_text()
    require("create_clock -name core -period 2000.0000" in sdc,"period")
    for d in ("input","output"):
        names=re.findall(r"^set_"+d+r"_delay 200\.0000 .*get_ports \{(\S+)\}\]",sdc,re.M)
        require(set(names)=={k for k in layout if layout[k]==d}-{"clk"} and len(names)==len(set(names)),d)
    arcs=parse(root/"rows_tt.lib",layout)
    require(arcs==parse(root/"rows_ss.lib",layout),"different arc sets")
    clk=trace((root/"routed_netlist.v").read_text(),8192,0)
    require(json.loads(json.dumps(clk))==json.loads((root/"clock.json").read_text()),"changed clock")
    cc=(root/"compile.log").read_text()
    require("X-2025.06-SP1_Full64" in cc, "VCS version")
    loads=re.findall(r'^Warning-\[TFIPC\].*\n.*\ngroq_native_rows, "(\w+) (clkload\d+)\( \.A \((\S+)\)\);"',cc,re.M)
    require(len(loads)==len(set(loads))==cc.count("Warning-[")==400,"unclassified instance warnings")
    sim=(root/"sim.log").read_text()
    bad=(root/"negative.log").read_text()
    require("ROWS_PASS checks=544 bits=278528" in sim and not re.search(r"Fatal:|Error-|timing violation",sim,re.I),"gate replay")
    require(bad.count("Fatal:")==1 and "ROW_MISMATCH step=0 row=0" in bad and "ROWS_PASS" not in bad,"negative")
    files="rows.v rows.tcl rows.lef rows_tt.lib rows_ss.lib routed_netlist.v global.odb global.sdc openroad.log limits.rpt setup_coverage.rpt compile.log sim.log negative.log"
    return dict(top="groq_native_rows",backend=single(r"^OpenROAD (\S+)",log),
                host="rgsver/node02",cpus="38-39",stage="one standalone global route with estimated parasitics",
                mapped_cells=42789,uses_in_bound_cluster=50,period_ns=2,die_side_um=side,clock=clk,
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",log,re.M)),pins=Counter(layout.values()),
                arcs=Counter(k[2] for k in arcs.elements()),overflow=overflow,
                electrical=elec,paths=paths,vcs=dict(version="X-2025.06-SP1",tfipc_clock_loads=len(loads),
                checks=544,bits=278528,sdf=False,flip_detected=True),sha256={f:file_hash(root/f) for f in files.split()})


if __name__=="__main__":
    print(json.dumps(check(Path(sys.argv[1])),indent=2))
