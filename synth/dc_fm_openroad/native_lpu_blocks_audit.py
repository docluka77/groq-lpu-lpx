"""Check the hierarchical LPU cut, including the original parent pin contract."""
from collections import Counter
import json
import mmap
from pathlib import Path
import re
import subprocess
import sys
from native_lpu_audit import masters
from native_cluster_rebind import read_doc
from native_bank_grt import single,require,file_hash


def check(root,pdk,original):
    subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=root,check=True)
    log=(root/"openroad.log").read_text()
    cut=json.loads((root/"cut.json").read_text())
    chip=cut["chip"]
    view=read_doc("cluster_interfaces")["masters"]["groq_native_lpu_"+str(chip)]
    require(file_hash(original)==view["abstract_sha256"],"unknown geometry")
    old=original.read_text().partition("\n  OBS")[0]
    new=(root/"block.lef").read_text().partition("\n  OBS")[0]
    require(old==new and old.count("\n  PIN ")==3419,"parent pin mismatch")
    require("LPU_CUT_DONE" in log and "LPU_LINK instances=422458 pins=3419" in log and
            not re.search(r"^\[ERROR|ORD-2011",log,re.M),"incomplete link")
    boxes={}
    for name,master,n,x,y,r,t,orient in re.findall(
            r"^LPU_HARD (\w+) (\w+) (\d+) (\d+) (\d+) (\d+) (\d+) (\w+)$",log,re.M):
        x,y,r,t=map(int,(x,y,r,t))
        dims=(243000,389880,746) if master=="groq_native_lmem" else (369900,369900,1583)
        require((r-x,t-y,int(n))==dims and 5400<=x<r<=858600 and 5400<=y<t<=858600,"geometry")
        for other in boxes.values():
            a,b,c,d=other["box_nm"]
            require(a>=r or c<=x or b>=t or d<=y,"overlap")
        boxes[name]=dict(master=master,box_nm=[x,y,r,t],orientation=orient,connected_signals=int(n))
    expected={f"u_{part}_{edge}":"groq_native_"+typ
              for part,typ in (("mxm","mxm"),("mem","lmem")) for edge in ("w","e")}
    require({name:b["master"] for name,b in boxes.items()}==expected,"block set")
    ties=Counter()
    for typ,n in re.findall(r"^ASAP7_TIES \S+ (\S+) (\d+)$",log,re.M):
        ties[typ]+=int(n)
    require(sum(ties.values())==int(single(r"^LPU_TIES (\d+)$",log)),"tie count")
    std=masters(pdk)
    seen=Counter()
    hard={}
    pin=re.compile(rb"\.(\w+)\(([^()]*)\)")
    cells=re.compile(rb"^ (\w+) +(\S+) +\((.*?)\);",re.M|re.S)
    with (root/"floorplan.v").open("rb") as f,mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        for m in cells.finditer(v):
            if m[1].decode() in expected.values():
                hard[m[2].decode()]=m[1].decode()
            else:
                used=sorted(p for p,expr in pin.findall(m[3]) if expr.strip())
                require(used==std[m[1]],"cell connectivity "+str(m[2]))
                seen[m[1].decode()]+=1
    require(hard==expected and seen==Counter(cut["master_counts"])+ties,"export inventory")
    sdc=(root/"floorplan.sdc").read_text()
    require("create_clock -name core -period 2000.0000" in sdc and
            "set_case_analysis 1 [get_ports {rst_n}]" in sdc,"clock/reset")
    for role,w in (("input",1753),("output",1664)):
        names=re.findall(r"^set_"+role+r"_delay 200\.0000 .*get_ports \{(\S+)\}\]",sdc,re.M)
        require(len(names)==len(set(names))==w,role)
    return dict(host="rgsver/node02",backend=single(r"^OpenROAD (\S+)",log),cpus="38-39",limit_gib=10,
                stage="LPU four-block import only",routed=False,chip=chip,cut=cut,blocks=boxes,
                period_ns=2,additional_ties=ties,logic_after_ties=sum(seen.values()),unchanged_signal_pins=3419,
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",log,re.M)),
                sha256={name:file_hash(root/name) for name in
                        ("floorplan.v","floorplan.odb","floorplan.sdc","block.lef","openroad.log","views.json")})


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
