"""Measure the extracted native MXM. Preserve negative timing as measured."""
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys
from native_bank_grt import file_hash, require, single
from native_cluster_rebind import read_doc
from native_memory_clocks import trace
from native_memory_view import parse
from native_mxm_gate_receipt import audit


def grt(root):
    subprocess.run(["sha256sum","--quiet","-c","sources.sha256"],cwd=root,check=True)
    require(file_hash(root/"mxm.v")==read_doc("mxm_reuse")["physical_input_sha256"],"source mismatch")
    log=(root/"openroad.log").read_text()
    require("OPENROAD_DONE top=groq_native_mxm tech=asap7" in log and
            not re.search(r"^\[ERROR|GRT-0026|Missing route to pin",log,re.M),"incomplete routing")
    timing=log.split("=== OR_METRICS_BEGIN ")[1].split("=== OR_METRICS_END")[0]
    side=float(single(r"die_side_um=([.\d]+) period_ns=2\.00? ===",timing))
    paths={}
    for c in ("tt","ss"):
        report=timing.split("--- Corner "+c.upper()+" (")[1].split("--- Corner")[0]
        pair=re.findall(r"^\s*([\d.-]+)\s+slack \((MET|VIOLATED)\)",report,re.M)
        ends=re.findall(r"^Endpoint: (\S+)",report,re.M)
        starts=re.findall(r"^Startpoint: (\S+)",report,re.M)
        require(len(pair)==len(ends)==len(starts)==2,"missing path")
        for i,(d,k) in enumerate((("max","setup"),("min","hold"))):
            slack,status=pair[i]
            n=int(single(rf"^ASAP7_NONPOSITIVE corner={c} delay={d} count=(\d+) group_limit=100000$",log))
            require((float(slack)>0)==(n==0) and (status=="MET")== (float(slack)>=0),"slack mismatch")
            require((root/f"{c}_{d}.rpt").stat().st_size>0,"empty report")
            rows=(root/f"{c}_{d}.rpt").read_text().splitlines()[2:]
            listed=[r.split() for r in rows if r.strip()]
            require(0<len(listed)<=100 and abs(float(listed[0][-1])-float(slack))<0.001,"path summary")
            source=Counter(r[0].split("[")[0] for r in listed)
            paths[c+"_"+k]=dict(slack_ps=float(slack),nonpositive_paths=n,start=starts[i],end=ends[i],
                                reported_starts_by_bus=source)
    overflow=list(map(int,single(r"^Total\s+.*?%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$",log)))
    coverage=(root/"setup_coverage.rpt").read_text().splitlines()
    elec={"max slew":0,"max capacitance":0}
    for line in (root/"limits.rpt").read_text().splitlines():
        if line.strip().startswith("max "):
            group=line.strip()
        if "(VIOLATED)" in line:
            elec[group]+=1
    lef=(root/"mxm.lef").read_text()
    require(single(r"^MACRO (\w+)$",lef)=="groq_native_mxm","wrong macro")
    layout={p:d.lower() for p,d in re.findall(r"^  PIN (\S+)\n(?:    USE (?:GROUND|POWER) ;\n)?    DIRECTION (\w+) ;",lef,re.M)}
    require(len(layout)==lef.count("\n  PIN "),"missing pin")
    for pg in ("VDD","VSS"):
        require(layout.pop(pg)=="inout",pg)
    require(Counter(layout.values())==Counter(input=920,output=663),"port count")
    sdc=(root/"global.sdc").read_text()
    require("create_clock -name core -period 2000.0000" in sdc and
            "set_case_analysis 1 [get_ports {rst_n}]" in sdc,"period/reset")
    for d in ("input","output"):
        names=re.findall(r"^set_"+d+r"_delay 200\.0000 .*get_ports \{(\S+)\}\]",sdc,re.M)
        require(set(names)=={k for k in layout if layout[k]==d}-{"clk","rst_n"} and len(names)==len(set(names)),d)
    net=root/"routed_netlist.v"
    clk=trace(net.read_text(),5557,0)
    control="MXM_CONTROL_FROM_CTS" in log
    if control:
        require("worst slack -2617.9363\nworst slack -421.8722\ntns -1005273.6875\nMXM_CONTROL_FROM_CTS" in log,
                "changed post-CTS start point")

    files="mxm.v mxm.tcl mxm.lef routed_netlist.v global.odb global.sdc limits.rpt setup_coverage.rpt post_cts.odb post_cts.sdc route.guide tt_max.rpt tt_min.rpt ss_max.rpt ss_min.rpt"
    if control:
        files+=" control.tcl"
    return layout,dict(top="groq_native_mxm",backend=single(r"^OpenROAD (\S+)",log),
                host="rgsver/node02",cpus="38-39" if control else "21,37",openroad_limit_gib=13 if control else 11,
                repair="none after post-CTS checkpoint" if control else "setup and hold",
                stage="one standalone global route with estimated parasitics",
                mapped_cells=445256,multipliers=256,period_ns=2,die_side_um=side,clock=clk,
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",log,re.M)),pins=Counter(layout.values()),
                wirelength_um=int(single(r"^\[INFO GRT-0018\] Total wirelength: (\d+) um$",log)),
                routed_nets=int(single(r"^\[INFO GRT-0014\] Routed nets: (\d+)$",log)),overflow=overflow,
                electrical=elec,paths=paths,setup_coverage=coverage,
                sha256={f:file_hash(root/f) for f in files.split()})


def measure(root,sim):
    layout,result=grt(root)
    log=(root/"openroad.log").read_text()
    require("MXM_VIEWS_DONE" in log,"unfinished timing models")
    arcs=parse(root/"mxm_tt.lib",layout)
    require(arcs==parse(root/"mxm_ss.lib",layout),"different arc sets")
    gate=audit(sim,root/"routed_netlist.v")
    loads=66 if "MXM_CONTROL_FROM_CTS" in log else int(single(r"^\[INFO CTS-0207\]\s+Leaf load cells (\d+)$",log))
    require(gate["tfipc"]==loads,"load inventory")
    result.update(gate=gate,vcs_cpus="38-39",arcs=Counter(k[2] for k in arcs.elements()))
    for name in ("openroad.log","mxm_tt.lib","mxm_ss.lib"):
        result["sha256"][name]=file_hash(root/name)
    return result


if __name__=="__main__":
    root=Path(sys.argv[1])
    result=grt(root)[1] if len(sys.argv)==2 else measure(root,Path(sys.argv[2]))
    print(json.dumps(result,indent=2))
