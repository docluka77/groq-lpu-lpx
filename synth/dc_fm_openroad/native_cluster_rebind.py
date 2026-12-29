"""Replace only two leaf definitions of the already linked 944-RAM gate map."""
from collections import Counter
from pathlib import Path
from hashlib import sha256
import json
import mmap
import re
import sys

from native_memory_bind import DOC, BLOCK, HEADER, ICU, ports, expand, require, file_hash

ROWS=br"\groq_native_rows$groq_native_cluster.a_rows[0].block_rf"
MEM=b"groq_native_lmem"
INSTANCE=re.compile(rb"^ {1,2}(\\\S+|[\w$]+) +(\\\S+|[\w$]+) +\(", re.M)


def read_doc(key):
    return json.loads((DOC/("native_"+key+".json")).read_text())


def bind(src, mem, rows, out):
    previous=read_doc("memory_bind")
    require(file_hash(src)==previous["netlist_sha256"],"different cluster")
    new={}
    for key, f, doc in ((MEM,mem,"lmem_east"),(ROWS,rows,"rows_repair")):
        proof=read_doc(doc)
        require(file_hash(f)==proof["sha256"]["routed_netlist.v"],"unknown export")
        require(all(v["slack_ps"]>0 and not v["nonpositive_paths"] for v in proof["paths"].values())
                and not any(proof["electrical"].values()) and not any(proof["overflow"]),"open GRT")
        block,=BLOCK.findall(f.read_bytes())
        name,=HEADER.findall(block)
        require(name==(MEM if key==MEM else b"groq_native_rows"),"wrong top")
        new[key]=block.replace(b"module "+name+b" ",b"module "+key+b" ",1)
    before, after, hashes = {}, {}, {}
    replaced=Counter()
    sites=Counter()
    out.mkdir()
    dst=out/"groq_native_cluster.v"
    with src.open("rb") as stream, mmap.mmap(stream.fileno(),0,access=mmap.ACCESS_READ) as data,dst.open("xb") as f:
        cursor=0
        for m in BLOCK.finditer(data):
            old=m[0]
            key,=HEADER.findall(old)
            require(key not in before,"duplicate module")
            hashes[key] = sha256(old).digest()
            before[key]=Counter(t for t,n in INSTANCE.findall(old))
            if key in new:
                require(ports(old) and ports(old)==ports(new[key]),"port drift")
                replaced[key]+=1
                f.write(data[cursor:m.start()])
                f.write(new[key])
                cursor=m.end()
                after[key]=Counter(t for t,n in INSTANCE.findall(new[key]))
            else:
                after[key]=before[key]
            for t in (MEM,ROWS):
                if t not in before[key]:
                    continue
                pins=sorted(p.split()[-1] for p in ports(new[t]))
                matches=re.findall(rb"^  "+re.escape(t)+rb" +\S+ +\((.*?)^  \);",old,re.M|re.S)
                require(len(matches)==before[key][t],"unparsed instance")
                for body in matches:
                    require(sorted(re.findall(rb"^    \.(\w+)\(",body,re.M))==pins,"named pins")
                    sites[t]+=1
        f.write(data[cursor:])
    require(replaced=={MEM:1,ROWS:1},"missing leaf")
    require(all(sites[k] == sum(v[k] for v in before.values()) > 0 for k in new),
            "missing named ports")
    orig, old_h=expand(before)
    require(orig==(15484889,944) and len(before)==182,"old inventory")
    (cells,ram),h=expand(after)
    require(ram==944 and h[ICU.decode()]["instances"]==8 and len(h)==182,"lost hierarchy")
    require(h[MEM.decode()]["instances"]==16 and h[ROWS.decode()]["instances"]==50,"multiplicity")
    require(multiplicity(h)==multiplicity(old_h),"changed instantiation")
    routed={key:h[key] for key in ["groq_native_"+part for part in ("lmem","imem","params","kv","kernel")]+[ROWS.decode()]}
    require(sum(entry["macros"]*entry["instances"] for entry in routed.values())==944,"SRAM coverage")
    (out/"hierarchy.json").write_text(json.dumps(h,indent=2)+"\n")
    covered=sum(t["cells"]*t["instances"] for t in routed.values())
    with dst.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as output:
        seen = set()
        for mo in BLOCK.finditer(output):
            name, = HEADER.findall(mo[0])
            require(name not in seen, "duplicate output")
            seen.add(name)
            if name in new:
                require(mo[0] == new[name], "rebound export mismatch")
            else:
                require(sha256(mo[0]).digest() == hashes[name], "unrelated edit")
        require(seen == set(before), "missing definition")
    return dict(source_sha256=previous["netlist_sha256"],netlist_sha256=file_hash(dst),
                definitions=len(h),macros=ram,standard_cells=cells,
                unchanged_definitions=len(h)-len(new),profile="registered fetch, one-cycle KV",
                subtrees=routed,within_routed_subtrees=covered,outside_routed_subtrees=cells-covered,
                interblock_routing=False,full_chip_timing=False)


def multiplicity(h):
    return {k:(v["instances"],v["macros"]) for k,v in h.items()}


if __name__=="__main__":
    print(json.dumps(bind(*map(Path,sys.argv[1:])),indent=2))
