"""Resolve VCS output coercion notices against the actual named-pin gate hierarchy."""
from collections import Counter, defaultdict
import json
import mmap
from pathlib import Path
import re
import sys

from native_bank_grt import file_hash, require
from native_cluster_rebind import read_doc
from native_memory_link import check as check_link

COERCED = re.compile(
    r'^Lint-\[PCTIO-L\].*?\n(.*?), (\d+)\n"([^"]+)"\s+Port "\3" declared as (\w+) '
    r'in module\s+"([^"]+)"\s+may\s+need\s+to\s+be\s+inout\.\s+Coercing\s+to inout\.', re.M)
HEADER = re.compile(rb"^module +\\?([^\s(]+)", re.M)
DECL = re.compile(rb"^ +(input|output) +(?:\[(\d+):0\] +)?(\w+);", re.M)
INST = re.compile(rb"^  (\\?\S+) +\S+ +\((.*?)^  \);", re.S|re.M)


def audit(root,pdk,net):
    vcs = check_link(root,pdk,net)
    txt=(root/"link.log").read_text()
    hits=COERCED.findall(txt)
    require(len(hits)==len(set(hits))==txt.count("Lint-[PCTIO-L]")==458,"coercion inventory")
    require(txt.count("Lint-[")==len(hits),"other lint diagnostic")
    refs=defaultdict(dict)
    for path,line,key,direction,name in hits:
        require(direction=="output" and Path(path).name==net.name,"unexpected port")
        refs[name][key]=int(line)
    models=read_doc("cluster_rebind")["models_sha256"]
    drivers={}
    for filename in models:
        if filename.startswith("fakeram"):continue
        f=pdk/"verilog/stdcell"/filename
        require(file_hash(f)==models[filename],"model drift")
        for name,body in re.findall(r"^module +(\w+) +\((.*?)^endmodule",f.read_text(),re.M|re.S):
            for direction,ports in re.findall(r"^\s*(input|output)\s+([\w, ]+);",body,re.M):
                for p in ports.split(","):
                    drivers[name,p.strip()]=direction
    with net.open("rb") as f,mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        spans={}
        width={}
        pos=0
        line=1
        for h in HEADER.finditer(v):
            name=h[1].decode()
            end=v.find(b"\nendmodule",h.start())
            require(end>h.start() and name not in spans,"duplicate module")
            line+=v[pos:h.start()].count(b"\n")
            pos=h.start()
            spans[name]=(pos,end)
            if name in refs:
                header=v[pos:v.find(b");",pos)].decode().splitlines()
                for k,at in refs[name].items():
                    require(0<=at-line<len(header) and re.search(r"\b"+k+r"\b", header[at-line]),
                            "VCS source line "+name+"."+k)
            for d,n,key in DECL.findall(v,pos,end):
                k=key.decode()
                drivers[name,k]=d.decode()
                width[name,k]=int(n or 0)+1
        require(len(spans)==182 and set(refs)<=set(spans),"missing definitions")
        totals=Counter()
        stats=defaultdict(Counter)
        for name,ports in refs.items():
            family=name.split("$")[0]
            body=v[slice(*spans[name])]
            matches=re.compile(rb"(?<![\w.$\\])("+b"|".join(p.encode() for p in ports)+rb")(?![\w$])(?:\[(\d+)(?::(\d+))?\])?")
            bits=Counter()
            pins=Counter()
            visits=Counter()
            def scan(segment, role):
                for k,hi,lo in matches.findall(segment):
                    visits[k]+=1
                    key=k.decode()
                    w=width[name,key]
                    h=int(hi) if hi else w-1
                    l=int(lo) if lo else (h if hi else 0)
                    require(0<=l<=h<w,"part select")
                    for i in range(l,h+1):
                        if role=="output":bits[key,i]+=1
                        else:pins[key,i]+=1
            for t,fields in INST.findall(body):
                if not matches.search(fields):continue
                child=t.decode().lstrip("\\")
                for p,expr in re.findall(rb"^\s*\.(\w+)\((.*)\),?$",fields,re.M):
                    if matches.search(expr):
                        spec=(child,p.decode())
                        require(spec in drivers,"unknown pin "+str(spec))
                        scan(expr,drivers[spec])
            for lhs,rhs in re.findall(rb"^  assign (.*?) = (.*?);$",body,re.M):
                scan(lhs,"output")
                scan(rhs,"input")
            # Subtract the module header and one output plus one wire declaration.
            raw=Counter(k for k,_,_ in matches.findall(body[body.index(b");")+2:]))
            for k in ports:
                wire = rb"^  wire (?:\[\d+:0\] +)?"+k.encode()+rb";$"
                require(len(re.findall(wire,body,re.M))==1,"missing wire "+k)
                require(raw[k.encode()]==visits[k.encode()]+2,
                        "unclassified use "+name+"."+k+" "+str((raw[k.encode()],visits[k.encode()])))
                require(drivers[name,k]=="output","wrong direction")
                w=width[name,k]
                ids=[bits[k,i] for i in range(w)]
                require(set(ids)=={1},"driver count "+name+"."+k)
                stats[family].update(ports=1,bits=w,read_locally=sum(pins[k,i]>0 for i in range(w)))
                totals.update(ids)
    require(len(refs)==146 and totals=={1:6125},"driver inventory")
    return dict(build=vcs,host="rgsver/node02",build_cpus="38-39",audit_cpus="38-39",
                build_limit_gib=10,audit_limit_mib=3328,scope="direct drivers in declaring definitions",
                log_sha256=file_hash(root/"link.log"),definitions=len(refs),output_declarations=len(hits),
                driver_histogram=totals,by_family=stats)


if __name__=="__main__":
    print(json.dumps(audit(*map(Path,sys.argv[1:])),indent=2))
