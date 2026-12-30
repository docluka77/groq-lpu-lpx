"""Check every scalar cell's named pins, TIE count, macro pins and SDC at LPU import."""
from collections import Counter
import json
import mmap
from pathlib import Path
import re
import subprocess
import sys

from native_bank_grt import file_hash, require, single
from native_cluster_rebind import read_doc


def masters(pdk):
    ports={}
    for name,digest in read_doc("cluster_rebind")["models_sha256"].items():
        if name.startswith("fakeram"):
            continue
        f=pdk/"verilog/stdcell"/name
        require(file_hash(f)==digest,"model drift")
        for typ,body in re.findall(rb"^module +(\w+) +\(([^;]*)\);",f.read_bytes(),re.M):
            ports[typ]=sorted(p.strip() for p in body.split(b","))
    return ports


def check(root,pdk):
    subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=root,check=True)
    src=json.loads((root/"mapped.json").read_text())
    log=(root/"openroad.log").read_text()
    require("LPU_FLOORPLAN_DONE" in log and "[ERROR" not in log,"unfinished")
    require(single(r"^OpenROAD (\S+)",log)=="v2.0-17598-ga008522d8","version")
    n,b=map(int,single(r"^LPU_LINK instances=(\d+) pins=(\d+)$",log))
    require(n==src["cells"]+2 and b==3419,"import inventory")
    macros=re.findall(r"^LPU_MEMORY (\w+) pins=746 at=(\d+) (\d+) orientation=(\w+)$",log,re.M)
    require(macros==[("u_mem_w","21600","237024","R0"),("u_mem_e","599400","237024","MY")],
            "memory placement")
    ties=Counter()
    for typ,count in re.findall(r"^ASAP7_TIES \S+ (\S+) (\d+)$",log,re.M):
        ties[typ]+=int(count)
    require(sum(ties.values())==int(single(r"^LPU_TIES (\d+)$",log)),"tie inventory")
    expected=Counter(src["master_counts"])+ties
    ports=masters(pdk)
    inventory=Counter()
    missing=Counter()
    pin=re.compile(rb"\.(\w+)\(([^()]*)\)")
    cells=re.compile(rb"^ (\w+) +(\S+) +\((.*?)\);",re.M|re.S)
    observed=set()
    with (root/"floorplan.v").open("rb") as f,mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        for m in cells.finditer(v):
            typ=m[1]
            if typ==b"groq_native_lmem":
                observed.add(m[2])
                continue
            require(typ in ports,"unknown cell "+str(typ))
            inventory[typ.decode()]+=1
            used=sorted(p for p,expr in pin.findall(m[3]) if expr.strip())
            if used!=ports[typ]:
                for p in set(ports[typ])-set(used):
                    missing[typ.decode()+"."+p.decode()]+=1
                require(set(used)<=set(ports[typ]) and len(used)==len(set(used)),"pin syntax")
    require(inventory==expected,"netlist masters "+str((expected-inventory,inventory-expected)))
    require(observed=={b"u_mem_w",b"u_mem_e"},"memory export")
    require(not missing, "unconnected standard cell pins "+str(missing))
    sdc=(root/"floorplan.sdc").read_text()
    require("create_clock -name core -period 2000.0000" in sdc and
            "set_case_analysis 1 [get_ports {rst_n}]" in sdc,"clock or reset")
    for role,w in (("input",1753),("output",1664)):
        names=re.findall(r"^set_"+role+r"_delay 200\.0000 .*get_ports \{(\S+)\}\]",sdc,re.M)
        require(len(names)==len(set(names))==w,role)
    return dict(chip=src["chip"],definitions=src["definitions"],standard_cells=src["cells"],
                additional_ties=ties,standard_cells_after_ties=sum(inventory.values()),signal_pins=b,
                detached_cell_pins=missing,macros=macros,
                warnings=Counter(re.findall(r"^\[WARNING ([^\]]+)\]",log,re.M)),
                sha256={name:file_hash(root/name) for name in
                        ("lpu.v","floorplan.v","floorplan.odb","floorplan.sdc","openroad.log")})


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
