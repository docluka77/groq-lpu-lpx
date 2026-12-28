"""Partition complete RTLIL definitions without flattening or losing instances."""
from pathlib import Path
import sys, json, re
from collections import Counter
from hashlib import sha256

TOP=b'\\groq_native_cluster'
RAM=b'\\fakeram7_2048x39'
MOD=re.compile(br"^module (\\\S+)\n",re.M)
PORT=re.compile(br"^  wire (?:[^\n]* )?(?:input|output|inout) \d+[^\n]*\n",re.M)
EDGE=re.compile(br"^  cell (\\groq_\S+|\\fakeram7_2048x39) (\S+)$",re.M)


def check(v,why):
    if not v:
        raise ValueError(why)


def refs(body):
    return Counter(ref for ref,_ in EDGE.findall(body))


def expand(table):
    memo={}
    def visit(name):
        if name not in memo:
            counts=Counter({name:1})
            for child,n in table[name].items():
                for key,mult in visit(child).items():
                    counts[key]+=mult*n
            memo[name]=counts
        return memo[name]
    total=visit(TOP)
    check(total[RAM]==944 and sum(total.values())==5846 and len(memo)==len(table),"hierarchy")
    return total


def split(source,root):
    data=source.read_bytes()
    prefix,body=data.split(b"\nattribute ",1)
    check(b"autoidx " in prefix,"input")
    blocks={}
    for s in (b"attribute "+body).split(b"\nend\n"):
        if not s:continue
        m,=MOD.findall(s)
        check(m not in blocks and (m.startswith(b'\\groq_') or m==RAM),m)
        blocks[m]=s+b"\nend\n"
    check(len(blocks)==192 and b"\\blackbox 1" in blocks[RAM],"definitions")
    edges={k:refs(v) for k,v in blocks.items()}
    total=expand(edges)
    ports={k:b"".join(PORT.findall(v)) for k,v in blocks.items()}
    for name,p in ports.items():
        check(p and len(p.splitlines())==len(re.findall(br"^  wire [^\n]*\b(?:input|output|inout) \d+ ",blocks[name],re.M)),name)
    groups=[]
    small=[]
    for m,b in blocks.items():
        if m in (TOP,RAM):continue
        if b.count(b"\n  cell ")>50000:
            groups.append([m])
        else:small.append(m)
    groups=([small[:8]] if len(small)>8 else [])+[[TOP]]+groups+[small[8:]]
    check(Counter(sum(groups,[]))==Counter(k for k in blocks if k!=RAM),"allocation")
    manifest=dict(source_sha256=sha256(data).hexdigest(),instances=sum(total.values())-1,macros=total[RAM],groups={})
    for i,group in enumerate(groups):
        name="g%02d"%i
        path=root/name
        path.mkdir()
        deps=sorted(set(c for k in group for c in edges[k])-set(group))
        with (path/'in.il').open("xb") as f:
            f.write(prefix+b"\n")
            for m in deps:
                if m==RAM:f.write(blocks[m])
                else:f.write(b"attribute \\blackbox 1\nmodule "+m+b"\n"+ports[m]+b"end\n")
            for m in group:f.write(blocks[m])
        manifest['groups'][name]=dict(definitions=[k.decode() for k in group],interfaces=[k.decode() for k in deps],
                                     sha256=sha256((path/'in.il').read_bytes()).hexdigest())
        print(name,'definitions',len(group),'interfaces',len(deps),'cells',sum(blocks[k].count(b"\n  cell ") for k in group))
    (root/"parts.json").write_text(json.dumps(manifest,indent=2)+'\n')


if __name__=="__main__":
    split(*map(Path,sys.argv[1:]))
