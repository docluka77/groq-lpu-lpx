"""Validate every cut bit against the original definition and audit the parent export."""
from collections import Counter
import json
import mmap
from pathlib import Path
import re
import subprocess
import sys
from native_bank_grt import file_hash, require, single
from native_lpu_audit import masters
from native_cluster_interfaces import verify_interfaces


def check(root,net,pdk):
    subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=root,check=True)
    src,abstracts,ns=verify_interfaces(root,net)
    log=(root/"openroad.log").read_text()
    require("CLUSTER_FLOORPLAN_DONE" in log and "[ERROR" not in log,"unfinished")
    ver=single(r"^OpenROAD (\S+)",log)
    require(ver=="v2.0-17598-ga008522d8","version")
    n,b=map(int,single(r"^CLUSTER_LINK instances=(\d+) pins=(\d+)$",log))
    require(n==src["standard_cells"]+69 and b==508,"import inventory")
    n,s,opens,unit=map(int,single(r"^CLUSTER_FIXED count=(\d+) signals=(\d+) open_outputs=(\d+) dbu=(\d+)$",log))
    require(n==69 and s==ns and unit==1000,"fixed inventory")
    placed=[]
    for key,x,y,r,t,num,no,name in re.findall(r"^CLUSTER_BLOCK (\w+) (\d+) (\d+) (\d+) (\d+) (\d+) (\d+) (.+)$",log,re.M):
        x,y,r,t=map(int,(x,y,r,t))
        require([r-x,t-y]==[round(v*unit) for v in abstracts[key]["size_um"]],"geometry "+key)
        require(5400<=x<r<=4314600 and 5400<=y<t<=3720600,"outside core")
        for item in placed:
            a,b,c,d=item["box_nm"]
            require(x>=c or r<=a or y>=d or t<=b,"overlap")
        placed.append(dict(master=key,name=name,box_nm=[x,y,r,t],signals=int(num),open_outputs=int(no)))
    require(Counter(i["master"] for i in placed)==Counter(src["instances"]) and
            len({i["name"] for i in placed})==n and sum(i["open_outputs"] for i in placed)==opens,"placement inventory")
    ties=Counter()
    for typ,count in re.findall(r"^ASAP7_TIES \S+ (\S+) (\d+)$",log,re.M):
        ties[typ]+=int(count)
    expected=Counter(src["master_counts"])+ties
    models=masters(pdk)
    inventory=Counter()
    missing=Counter()
    observed=Counter()
    pin=re.compile(rb"\.(\w+)\(([^()]*)\)")
    cells=re.compile(rb"^ (\w+) +(\S+) +\((.*?)\);",re.M|re.S)
    with (root/"cluster.v").open("rb") as f,mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        for m in cells.finditer(v):
            typ=m[1]
            if typ.decode() in abstracts:
                observed[typ.decode()]+=1
                continue
            require(typ in models,"unknown cell "+str(typ))
            inventory[typ.decode()]+=1
            used=sorted(p for p,expr in pin.findall(m[3]) if expr.strip())
            if used!=models[typ]:
                for p in set(models[typ])-set(used):
                    missing[typ.decode()+"."+p.decode()]+=1
                require(set(used)<=set(models[typ]) and len(used)==len(set(used)),"pin syntax")
    require(inventory==expected,"netlist masters "+str((expected-inventory,inventory-expected)))
    require(observed==Counter(src["instances"]),"missing blocks "+str(observed))
    require(not missing, "unconnected standard cell pins "+str(missing))
    return dict(host="rgsver/node02",tool="OpenROAD "+ver,cpus="38-39",openroad_limit_gib=16,
                stage="geometry only, no timing model for LPU partitions",routed=False,
                kv_cycles=1,die_um=[4320,3726],cut=src,additional_ties=ties,
                parent_standard_cells_after_ties=sum(inventory.values()),detached_cell_pins=missing,
                top_signal_ports=508,fixed_blocks=n,signal_terminals=s,open_outputs=opens,open_inputs=0,
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",log,re.M)),masters=abstracts,placed=placed,
                sha256={name:file_hash(root/name) for name in
                        ("cluster.v","cluster.odb","counts.json","masters.json","openroad.log")})


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
