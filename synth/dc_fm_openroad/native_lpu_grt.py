"""Check physical tie coverage, clock roots and timing for the native LPU."""
from collections import Counter
from pathlib import Path
import json
import re
import subprocess
import sys

from native_bank_grt import file_hash,require,single
from native_cluster_rebind import read_doc
from native_lpu_cts_receipt import check as cts_check


def continuity(gates,coverage):
    bufs={}
    ties={}
    clocks={}
    blocks={}
    pins={}
    for cell,name,body in re.findall(r"^ (\w+) +(\S+) +\((.*?)\);",gates,re.M|re.S):
        if not cell.startswith(("BUF","DFF","TIE","groq_native_")):
            continue
        ports={k:v.strip() for k,v in re.findall(r"\.(\w+)\(([^()]*)\)",body)}
        if cell.startswith("BUF"):
            if "Y" not in ports:
                require(re.fullmatch(r"clkload\d+",name),"unknown open output")
                continue
            net=ports["Y"]
            require(net not in bufs and net and ports["A"],"bad buffer")
            bufs[net]=ports["A"]
        elif cell.startswith("TIE"):
            require(cell in ("TIELOx1_ASAP7_75t_R","TIEHIx1_ASAP7_75t_R"),cell)
            level=int(cell.startswith("TIEHI"))
            net=ports["H" if level else "L"]
            require(net not in ties and net,"bad tie")
            ties[net]=level
        elif cell.startswith("DFF"):
            require(name not in clocks and ports["CLK"],"bad clock")
            clocks[name]=ports["CLK"]
        else:
            require(name not in blocks and name not in clocks,"duplicate block")
            blocks[name]=cell
            clocks[name]=ports.pop("clk")
            for port,value in ports.items():
                key=name+"/"+port
                if value.startswith("{"):
                    require(value.endswith("}"),"unterminated vector")
                    for i,v in enumerate(reversed(value[1:-1].split(","))):
                        pins[f"{key}[{i}]"]=v.strip()
                else:
                    pins[key]=value
    require(set(blocks)=={"u_mem_e","u_mem_w","u_mxm_e","u_mxm_w"} and
            len(clocks)==33621+4,"clock sink inventory")
    require(not (set(bufs)&set(ties)) and "clk" not in bufs and "clk" not in ties,"driver overlap")
    def source(net):
        visited=set()
        while net in bufs:
            require(net not in visited,"buffer loop")
            visited.add(net)
            net=bufs[net]
        return net,len(visited)
    depths=Counter()
    macro={}
    for name,net in clocks.items():
        root,n=source(net)
        require(root=="clk","disconnected clock "+name+" ends at "+root)
        if name in blocks:
            macro[name]=n
        else:
            depths[n]+=1
    require(coverage[0]=="Warning: There are 442 unconstrained endpoints." and len(coverage)==443,"check_setup")
    endpoints={v.strip() for v in coverage[1:]}
    found={}
    for k,v in pins.items():
        root,n=source(v)
        if root in ties:
            found[k]=(root,n)
    require(set(found)==endpoints and len(endpoints)==442,
            "incorrect constant coverage "+str(sorted(set(found)^endpoints)[:12]))
    require(len({v[0] for v in found.values()})==442,"shared tie")
    counts=Counter(k.split("/")[0] for k in found)
    return dict(registers=sum(depths.values()),register_clock_depth=depths,macro_clock_depth=macro,
                unconnected_clocks=0,unconstrained_endpoints=len(endpoints),constant_by_block=counts,
                constant_levels=Counter(ties[root] for root,n in found.values()),
                constant_buffer_depth=Counter(n for root,n in found.values()))


def check(base,root):
    first=cts_check(base,root)
    require(json.loads(json.dumps(first))==read_doc("lpu_cts"),"checkpoint mismatch")
    log=(root/"openroad.log").read_text()
    require("OPENROAD_DONE top=groq_native_lpu tech=asap7" in log and
            not re.search(r"^\[ERROR|GRT-0026|Missing route to pin|ORD-2011",log,re.M),"incomplete global route")
    wiring=continuity((root/"routed_netlist.v").read_text(),(root/"setup_coverage.rpt").read_text().splitlines())
    paths={}
    for c in ("tt","ss"):
        report=log.split("--- Corner "+c.upper()+" (")[1].split("--- Corner")[0]
        pair=re.findall(r"^\s*([\d.-]+)\s+slack \((MET|VIOLATED)\)",report,re.M)
        ends=re.findall(r"^Endpoint: (\S+)",report,re.M)
        starts=re.findall(r"^Startpoint: (\S+)",report,re.M)
        require(len(pair)==len(ends)==len(starts)==2,"missing path")
        for i,(d,k) in enumerate((("max","setup"),("min","hold"))):
            slack,status=pair[i]
            n=int(single(rf"^ASAP7_NONPOSITIVE corner={c} delay={d} count=(\d+) group_limit=100000$",log))
            require((float(slack)>0)==(n==0) and (status=="MET")== (float(slack)>=0),"slack mismatch")
            rows=(root/f"{c}_{d}.rpt").read_text().splitlines()[2:]
            listed=[r.split() for r in rows if r.strip()]
            require(len(listed)==100 and abs(float(listed[0][-1])-float(slack))<0.001,"path summary")
            paths[c+"_"+k]=dict(slack_ps=float(slack),nonpositive_paths=n,start=starts[i],end=ends[i],
                                worst_100_starts=Counter(r[0].split("/")[0].split("[")[0] for r in listed))
    overflow=list(map(int,single(r"^Total\s+.*?%\s+(\d+)\s*/\s*(\d+)\s*/\s*(\d+)\s*$",log)))
    elec={"max slew":0,"max capacitance":0}
    cap=[]
    for line in (root/"limits.rpt").read_text().splitlines():
        if line.strip().startswith("max "):
            group=line.strip()
        if "(VIOLATED)" in line:
            elec[group]+=1
            if group=="max capacitance":
                cap.append(line.split()[0])
    files="run.tcl metrics.tcl openroad.log routed_netlist.v global.odb global.sdc limits.rpt setup_coverage.rpt route.guide tt_max.rpt tt_min.rpt ss_max.rpt ss_min.rpt"
    return dict(host="rgsver/node02",cpus="38-39",container_limit_gib=18,tool=first["tool"],chip=1,
                stage="hierarchical LPU global routing with estimated RC",period_ns=2,closure=False,
                clocks_and_constants=wiring,paths=paths,electrical=elec,cap_pins=cap,overflow=overflow,
                wirelength_um=int(single(r"^\[INFO GRT-0018\] Total wirelength: (\d+) um$",log)),
                routed_nets=int(single(r"^\[INFO GRT-0014\] Routed nets: (\d+)$",log)),
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",log,re.M)),
                sha256={f:file_hash(root/f) for f in files.split()})


if __name__=="__main__":
    print(json.dumps(check(*[Path(p).resolve() for p in sys.argv[1:]]),indent=2))
