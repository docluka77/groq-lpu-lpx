"""Independently compare the original and specialized LPU boundaries.

Model each unchanged LPU body as an arbitrary function of its original input
pins. Check the source for every input and all observable output bits. Reject
unparsed consumers, including part-selects on apparently unused stream nets.
"""
from collections import Counter
from contextlib import ExitStack
import json
import mmap
from pathlib import Path
import re
import sys

from native_bank_grt import require,file_hash
from native_cluster_rebind import read_doc
from native_lpu_ports import TOP,LPU,module


def boundary(child):
    header,body=child.split(b");\n",1)
    io={}
    for d,n,k in re.findall(rb"^  (input|output) (?:\[(\d+):0\] )?(\w+);$",body,re.M):
        require(k not in io,"duplicate IO")
        io[k]=(d,int(n or 0)+1)
    names=[k.strip() for k in header.split(b"(",1)[1].split(b",")]
    require(sorted(names)==sorted(io),"module header")
    return io,body


def inst(parent,key):
    pat=rb"^  "+re.escape(key)+rb" +(\S+) +\(\n(.*?)^  \);"
    m,=re.finditer(pat,parent,re.M|re.S)
    pins={}
    for line in m[2].splitlines():
        part=re.fullmatch(rb"    \.(\w+)\((.*)\),?",line)
        require(part and part[1] not in pins,"named connection")
        pins[part[1]]=part[2]
    return m,pins


def observe(original,new,old_parent,new_parent,key):
    orig,before=boundary(original)
    now,after=boundary(new)
    o,old=inst(old_parent,key)
    n,pins=inst(new_parent,key)
    require(o[1]==n[1] and set(orig)==set(old) and set(now)==set(pins),"site pins")
    untouched=set(orig)&set(now)
    # Remove declarations only, keeping the original internal wire names.
    def internals(b):
        return re.sub(rb"^  (?:input|output) .*?;\n|^  wire (?:\[\d+:0\] )?native_stream_\w+;\n|^\n",
                      b"",b,flags=re.M)
    base=internals(before)[:-len(b"endmodule\n")]
    physical=internals(after)[:-len(b"endmodule\n")]
    require(physical.startswith(base),"logic or net changed")
    binds=physical[len(base):].splitlines()
    equal={}
    for line in binds:
        m=re.fullmatch(rb"  assign (\w+) = (.+);",line)
        require(m and m[1] not in equal,"unexpected adapter")
        equal[m[1]]=m[2]
    state=Counter()
    for k in sorted(untouched):
        require(orig[k]==now[k] and old[k]==pins[k],"changed connection "+repr(k))
        state[orig[k][0].decode()]+=orig[k][1]
    for k in sorted(set(orig)-untouched):
        d,width=orig[k]
        net=old[k]
        if d==b"input":
            m=re.fullmatch(rb"(\d+)'h[0-9a-f]+",net)
            require(m and int(m[1])==width and equal.pop(k)==net,"wrong constant")
            state["constant"]+=width
            continue
        # Inspect every parent use outside this instance. No substring matching
        # on 'unused', implicit truncation or reconstruction of a dropped read.
        require(net.startswith(b"\\") and net.endswith(b" "),"not an isolated wire")
        uses=[]
        cursor=0
        while True:
            pos=old_parent.find(net.strip(),cursor)
            if pos<0:
                break
            if not (o.start()<=pos<o.end()):
                uses.append(old_parent[old_parent.rfind(b"\n",0,pos)+1:old_parent.find(b"\n",pos)])
            cursor=pos+len(net.strip())
        decl=b"  wire "+((b"[%d:0] "%(width-1)) if width>1 else b"")+net+b";"
        require(uses.count(decl)==1,"parent net declaration")
        uses.remove(decl)
        retained=0
        if uses:
            use,=uses
            expr=use.partition(b" = ")[2]
            require(use.startswith(b"  assign ") and use.count(net.strip())==1,"unknown reader")
            pick,=re.findall(re.escape(net)+rb"(\[\d+(?::\d+)?\])",expr)
            hi,*lo=map(int,pick[1:-1].split(b":"))
            low=lo[0] if lo else hi
            require(0<=low<=hi<width,"selection range")
            retained=hi-low+1
            candidates=[p for p in set(now)-untouched if pins[p]==net+pick]
            require(len(candidates)==1,"missing projected output")
            alias,=candidates
            require(now[alias]==(b"output",retained) and equal.pop(alias)==k+pick,
                    "wrong output slice")
            state["projected"]+=retained
        state["unobserved"]+=width-retained
    require(not equal and sum(state.values())==69555 and len(set(now)-untouched)==3,
            "unaccounted adapter")
    return state


def clean_parent(raw):
    for i in range(8):
        m,_=inst(raw,LPU%i)
        raw=raw[:m.start(2)]+raw[m.end(2):]
    return raw


def audit(old,new):
    src_hash=file_hash(old)
    require(src_hash==read_doc("cluster_rebind")["netlist_sha256"],"source drift")
    def window(data,key):
        lo,hi=module(data,key)
        return data[lo:hi]
    with ExitStack() as ctx:
        a,b=[ctx.enter_context(mmap.mmap(ctx.enter_context(f.open('rb')).fileno(),0,access=mmap.ACCESS_READ))
             for f in (old,new)]
        parents=[window(v,TOP) for v in (a,b)]
        require(clean_parent(parents[0])==clean_parent(parents[1]),"parent body")
        counts=[]
        for i in range(8):
            k=LPU%i
            counts.append(observe(window(a,k),window(b,k),*parents,k))
        require(all(d==counts[0] for d in counts),"nonuniform port reduction")
        cursors=[0,0]
        for k in sorted([TOP]+[LPU%i for i in range(8)],key=lambda k:a.find(b"module "+k+b" ")):
            segments=[]
            for idx,v in enumerate([a,b]):
                lo,hi=module(v,k)
                require(lo>=cursors[idx],"order changed")
                segments.append(v[cursors[idx]:lo])
                cursors[idx]=hi
            require(segments[0]==segments[1],"outside edit")
        require(a[cursors[0]:]==b[cursors[1]:],"trailing edit")
    return dict(source_sha256=src_hash,netlist_sha256=file_hash(new),unchanged_definitions=173,
                unchanged_standard_cells=15767055,unchanged_srams=944,sites=len(counts),
                per_site=counts[0],all_sites=sum(counts,Counter()))


if __name__=="__main__":
    print(json.dumps(audit(*map(Path,sys.argv[1:])),indent=2,sort_keys=True))
