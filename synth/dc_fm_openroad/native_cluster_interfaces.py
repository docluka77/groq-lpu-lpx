"""Match per-bit physical terminals to their original mapped Verilog definitions."""
import json
import mmap
from pathlib import Path
import re
import sys
from native_bank_grt import file_hash, require
from native_cluster_rebind import read_doc
from native_cluster_physical import BLOCKS
from native_memory_bind import BLOCK,HEADER,ports


def bitpins(mod):
    pins={}
    for line in ports(mod):
        parts=line.decode().split()
        if len(parts)==2:
            pins[parts[1]]=parts[0]
        else:
            for i in range(int(parts[1][1:].split(":")[0])+1):
                pins[f"{parts[2]}[{i}]"]=parts[0]
    return pins


def verify_interfaces(root,net):
    source=json.loads((root/"counts.json").read_text())
    abstracts=json.loads((root/"masters.json").read_text())
    require(file_hash(net)==source["source_sha256"]==read_doc("lpu_ports")["netlist_sha256"],"parent provenance")
    require(file_hash(root/"parent.v")==source["parent_sha256"],"cut provenance")
    count=source["instances"]
    require(len(count)==len(abstracts)==13 and sum(count.values())==69,"block count")
    named={}
    with net.open("rb") as stream,mmap.mmap(stream.fileno(),0,access=mmap.ACCESS_READ) as v:
        for match in BLOCK.finditer(v):
            block=match[0]
            original,=HEADER.findall(block)
            if original not in BLOCKS:
                continue
            key=BLOCKS[original].decode()
            meta=abstracts[key]
            path=root/"lef"/(key+".lef")
            require(file_hash(path)==meta["lef_sha256"],key)
            text=path.read_text()
            terms=re.findall(r"^  PIN (\S+)\n(?:    USE \w+ ;\n)?    DIRECTION (\w+) ;",text,re.M)
            sig={p:d.lower() for p,d in terms if d!="INOUT"}
            require(len(sig)==meta["inputs"]+meta["outputs"] and sig==bitpins(block),"cut mismatch "+key)
            named[key]=len(sig)*count[key]
    require(set(named)==set(count),"missing interface")
    return source,abstracts,sum(named.values())


if __name__=="__main__":
    src,views,n=verify_interfaces(*map(Path,sys.argv[1:]))
    print(json.dumps(dict(host="rgsver/node02",tool="OpenROAD v2.0-17598-ga008522d8",
                          stage="physical interfaces, before parent import",kv_cycles=1,
                          export_cpu=38,export_limit_gib=9,check_cpu=21,
                          signal_terminals=n,masters=views,cut=src),indent=2))
