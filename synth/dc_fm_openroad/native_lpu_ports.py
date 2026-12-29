"""Specialize only LPU boundary declarations at the exact native parent sites.

Keep the original internal nets and all standard cells. Never infer connectivity
from a signal name. Preserve slot readback and both valid signals, down to their exact slices.
"""
from collections import Counter
from pathlib import Path
import json
import mmap
import re
import sys

from native_bank_grt import file_hash, require
from native_cluster_rebind import read_doc
from native_memory_bind import ports

TOP = br"\groq_dragonfly_8chip_cluster$groq_native_cluster.mac.engine.cluster"
LPU = br"\groq_lpu_top$groq_native_cluster.mac.engine.cluster.gen_chip[%d].u_lpu"
FIELD = re.compile(rb"^    \.(\w+)\((.+)\),?$",re.M)
DECL = re.compile(rb"^  (input|output) (\[(\d+):0\] )?(\w+);$",re.M)
NUM = re.compile(rb"(\d+)'h([0-9a-fA-F]+)")


def module(data,name):
    prefix=b"module "+name+b" "
    start=data.find(prefix)
    end=data.find(b"\nendmodule\n",start)
    require(start>=0 and end>start and data.find(prefix,start+1)<0,"missing or duplicate module")
    return start,end+11


def specialize(name,child,parent):
    prefix=b"module "+name+b" ("
    header,sep,body=child.partition(b");\n")
    require(header.startswith(prefix) and sep,"module header")
    order=[k.strip() for k in header[len(prefix):].split(b",")]
    decl={m[4]:m for m in DECL.finditer(child)}
    require(len(ports(child))==len(order)==len(decl) and set(order)==set(decl),"child signature")
    site,=re.finditer(rb"^  "+re.escape(name)+rb" +\S+ +\(\n(.*?)^  \);",parent,re.M|re.S)
    conns=FIELD.findall(site[1])
    require(len(conns)==len(order) and set(k for k,_ in conns)==set(order),"port coverage")
    require(b",\n".join(b"    ."+k+b"("+v+b")" for k,v in conns)+b"\n"==site[1],"pin syntax")
    removed={}
    assignments=[]
    slices={}
    report={}
    for k,value in conns:
        m=decl[k]
        w=int(m[3] or b"0")+1
        role=m[1].decode()
        literal=NUM.fullmatch(value)
        if literal:
            require(role=="input" and int(literal[1])==w and int(literal[2],16).bit_length()<=w,
                    "literal size or direction")
            role="local_constant"
            assignments.append(b"  assign "+k+b" = "+value+b";\n")
        elif role=="output" and re.fullmatch(rb"\\[^\s]+ ",value):
            net=value.strip()
            # Require exactly the declaration and this connection. Even a
            # part-select on an otherwise dangling bus disqualifies removal.
            wire=b"  wire "+(m[2] or b"")+net+b" ;\n"
            if parent.count(net)==2 and parent.count(wire)==1:
                role="local_output"
            elif k in (b"stream_data_west_o",b"stream_valid_east_o",b"stream_valid_west_o"):
                # Only one use outside the declaration and the port connection
                # is permitted, and it must be an explicit RHS slice.
                require(parent.count(net)==3 and parent.count(wire)==1,"nonlocal readback")
                rhs,=[s for s in re.findall(rb"^  assign .*? = (.*?);$",parent,re.M) if net in s]
                selection,=re.findall(re.escape(value)+rb"(\[\d+(?::\d+)?\])",rhs)
                expected={b"stream_data_west_o":b"[14335:14208]", b"stream_valid_east_o":b"[112]",
                          b"stream_valid_west_o":b"[111]"}
                require(selection==expected[k],"new readback map")
                n=128 if b":" in selection else 1
                require(n<w,"invalid narrowing")
                export=b"native_"+k
                require(export not in child and export not in parent,"name collision")
                dim=b"[127:0] " if n>1 else b""
                decls=b"  output "+dim+export+b";\n  wire "+dim+export+b";\n"
                slices[k]=(export,value+selection,decls)
                assignments.append(b"  assign "+export+b" = "+k+selection+b";\n")
                report[export.decode()]=["output",n]
                w-=n
                role="local_tail"
        if role.startswith("local_"):
            local=b"  wire "+(m[2] or b"")+k+b";"
            require(body.count(local+b"\n")==1 and body.count(m[0]+b"\n")==1,"missing internal net")
            removed[k]=m[0]+b"\n"
        report[k.decode()]=[role,w]
    require(len(slices)==3, "partially consumed streams changed")
    kept=[k for k in order if k not in removed]+[v[0] for v in slices.values()]
    new_header=prefix+b", ".join(kept)+b");\n"
    cut=DECL.sub(lambda m: b"" if m[4] in removed else m[0],body)
    # No assignments or cell connections may change within the original body.
    require(DECL.sub(b"",cut)==DECL.sub(b"",body),"body drift")
    child_out=new_header+b"".join(v[2] for v in slices.values())+cut[:-10]+b"".join(assignments)+b"endmodule\n"
    require(cut.endswith(b"endmodule\n") and len(ports(child_out))==len(kept),"export")
    keep_conns=[(k,v) for k,v in conns if k not in removed]
    keep_conns.extend((v[0],v[1]) for v in slices.values())
    pinout=b",\n".join(b"    ."+k+b"("+v+b")" for k,v in keep_conns)+b"\n"
    require(FIELD.findall(pinout)==keep_conns,"parent connections")
    stats=Counter()
    for role,w in report.values():
        stats[role]+=w
    require(sum(stats.values())==69555,"unexpected LPU size")
    require(stats["input"]==1755 and stats["output"]==1664,"pin budget")
    return child_out,(site.start(1),site.end(1),pinout),report,stats


def build(src,out):
    digest=file_hash(src)
    require(digest==read_doc("cluster_rebind")["netlist_sha256"],"wrong parent netlist")
    out.mkdir()
    dst=out/"groq_native_cluster.v"
    with src.open("rb") as fp,mmap.mmap(fp.fileno(),0,access=mmap.ACCESS_READ) as v:
        i,j=module(v,TOP)
        parent=v[i:j]
        replacements=[]
        edits=[]
        data={}
        for chip in range(8):
            k=LPU%chip
            a,b=module(v,k)
            require(v.find(k+b" ")>=0 and len(re.findall(re.escape(k)+rb" ",v))==2,
                    "non-unique specialization")
            child,entry,report,stats=specialize(k,v[a:b],parent)
            edits.append(entry)
            replacements.append((a,b,child))
            data[str(chip)]=dict(counts=stats,ports=report)
        for a,b,change in sorted(edits,reverse=True):
            parent=parent[:a]+change+parent[b:]
        replacements.append((i,j,parent))
        prev=0
        with dst.open("xb") as f:
            for a,b,change in sorted(replacements):
                require(a>=prev,"overlapping replacement")
                f.write(v[prev:a])
                f.write(change)
                prev=b
            f.write(v[prev:])
    (out/"ports.json").write_text(json.dumps(data,indent=2,sort_keys=True)+"\n")
    return dict(source_sha256=digest,netlist_sha256=file_hash(dst),port_inventory_sha256=file_hash(out/"ports.json"),
                sites={k:v["counts"] for k,v in data.items()},source_bits_per_site=69555)


if __name__=="__main__":
    print(json.dumps(build(*map(Path,sys.argv[1:])),indent=2))
