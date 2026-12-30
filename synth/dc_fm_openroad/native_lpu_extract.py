"""Extract a single connected LPU hierarchy, using the routed memory as a block."""
from collections import Counter
import json
import mmap
from pathlib import Path
import sys

from native_bank_grt import file_hash, require
from native_cluster_rebind import read_doc
from native_gate_storage import INSTANCE
from native_lpu_ports import LPU
from native_memory_bind import BLOCK, HEADER


def extract(src, chip, out):
    ref=read_doc("lpu_ports")
    require(0<=chip<8 and file_hash(src)==ref["netlist_sha256"],"wrong source or chip")
    top=LPU%chip
    mem=b"groq_native_lmem"
    with src.open("rb") as f,mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        spans={}
        for m in BLOCK.finditer(v):
            key,=HEADER.findall(m[0])
            require(key not in spans,"duplicate module")
            spans[key]=m.span()
        require(len(spans)==182 and mem in spans,"unexpected hierarchy")
        visited={}
        def walk(name):
            if name in visited:
                return visited[name]
            count=Counter()
            for child,n in Counter(INSTANCE.findall(v[slice(*spans[name])])).items():
                if child==mem or child.endswith(b"_ASAP7_75t_R"):
                    count[child]+=n
                else:
                    for k,mult in walk(child).items():
                        count[k]+=n*mult
            visited[name]=count
            return count
        counts=walk(top)
        require(counts.pop(mem)==2 and sum(counts.values())==1312966-5*(chip==0),"master inventory")
        with out.open("xb") as dst:
            for k in visited:
                b=v[slice(*spans[k])]
                if k==top:
                    b=b.replace(b"module "+k+b" ",b"module groq_native_lpu ",1)
                dst.write(b)
    return dict(chip=chip,definitions=len(visited),cells=sum(counts.values()),memories=2,
                top=top.decode(),netlist_sha256=file_hash(out),
                master_counts={k.decode():n for k,n in sorted(counts.items())})


if __name__=="__main__":
    print(json.dumps(extract(Path(sys.argv[1]),int(sys.argv[2]),Path(sys.argv[3])),indent=2))
