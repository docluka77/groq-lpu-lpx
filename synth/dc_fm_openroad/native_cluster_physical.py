"""Cut the complete cluster at physical partitions. Preserve each distinct LPU ID."""
from collections import Counter
from pathlib import Path
import json
import mmap
import re
import sys

from native_bank_grt import require,file_hash
from native_cluster_rebind import read_doc,ROWS
from native_gate_storage import INSTANCE,TOP
from native_lpu_ports import LPU
from native_memory_bind import BLOCK,HEADER

BLOCKS={ROWS:b"groq_native_rows"}
BLOCKS.update({LPU%i: b"groq_native_lpu_%d"%i for i in range(8)})
FIXED=(b"groq_native_imem",b"groq_native_params",b"groq_native_kv",b"groq_native_kernel")
BLOCKS.update({k:k for k in FIXED})


def cut(src,out):
    require(file_hash(src)==read_doc("lpu_ports")["netlist_sha256"],"unknown cluster")
    with src.open("rb") as f,mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        spans={}
        for block in BLOCK.finditer(v):
            key,=HEADER.findall(block[0])
            require(key not in spans,"duplicate definition")
            spans[key]=block.span()
        require(len(spans)==182 and set(BLOCKS)<=set(spans),"missing block")
        used={}
        def walk(name):
            if name in used:
                return used[name]
            total=Counter()
            for child,n in Counter(INSTANCE.findall(v[slice(*spans[name])])).items():
                if child in BLOCKS:
                    total[BLOCKS[child]]+=n
                elif child.endswith(b"_ASAP7_75t_R"):
                    total[child]+=n
                else:
                    for k,m in walk(child).items():
                        total[k]+=m*n
            used[name]=total
            return total
        table=walk(TOP)
        macros={v.decode():table.pop(v) for v in BLOCKS.values()}
        require(sorted(macros.values())==[1]*11+[8,50],"lost a partition")
        require(sum(table.values())==2287340,"parent logic count "+str(sum(table.values())))
        with out.open("xb") as dst:
            for name in used:
                body=v[slice(*spans[name])]
                for a,b in BLOCKS.items():
                    if a!=b and a in body:
                        body=re.sub(rb"^  "+re.escape(a)+rb" ",b"  "+b+b" ",body,flags=re.M)
                dst.write(body)
    return dict(source_sha256=file_hash(src),parent_sha256=file_hash(out),definitions=len(used),
                instances=macros,standard_cells=sum(table.values()),
                master_counts={k.decode():n for k,n in sorted(table.items())})


if __name__=="__main__":
    print(json.dumps(cut(*map(Path,sys.argv[1:])),indent=2))
