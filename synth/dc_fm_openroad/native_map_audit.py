"""Audit each Yosys partition against its original RTLIL and assemble gates."""
from pathlib import Path
from collections import Counter
from hashlib import sha256
import json
import re
import sys

from native_map_split import check, TOP, RAM, MOD, PORT, EDGE, expand

CELL = re.compile(br"^  cell (\S+) ",re.M)
VER = re.compile(br"^module (\\\S+|\w+)\s*\(",re.M)
TYPES = re.compile(br"^  (\\\S+|[\w$]+) +(?:\\\S+|[\w$]+) +\(",re.M)


def digest(f):
    h=sha256()
    with f.open("rb") as inp:
        for block in iter(lambda:inp.read(1048576),b''):
            h.update(block)
    return h.hexdigest()


def read(f):
    modules={}
    with f.open("rb") as inp:
        data=inp.read()
    for part in data.split(b"\nend\n"):
        if not part:continue
        name,=MOD.findall(part)
        check(name not in modules,name)
        modules[name]=part+b"\n"
    return modules


def vername(name):
    return name if b"$" in name else name[1:]


def group(d,meta):
    files={n:h for h,n in (l.split() for l in (d/'done.sha256').read_text().splitlines())}
    check(set(files)=={'in.il','generic.il','flops.il','mapped.il','mapped.v','mapped.stat'},d)
    check(files['in.il']==meta['sha256'],d)
    for f in files:
        check(digest(d/f)==files[f],d/f)
    for f in ['synth.log','yosys.log']:
        s=(d/f).read_text()
        check("Found and reported 0 problems." in s and 'ERROR:' not in s,d/f)
    before=read(d/'in.il')
    after=read(d/'mapped.il')
    defs={n.encode() for n in meta['definitions']}
    deps={n.encode() for n in meta['interfaces']}
    check(before.keys()==defs|deps and not (defs&deps),d)
    check({n for n in after if n.startswith(b'\\groq_') or n==RAM}==defs|deps,d)
    gate=(d/'mapped.v').read_bytes()
    names=VER.findall(gate)
    check(len(names)==len(set(names))==len(defs) and set(names)=={vername(n) for n in defs},"gate modules")
    actual=Counter()
    counts={}
    refs={}
    ports={}
    for n in before:
        p=sorted(PORT.findall(before[n]))
        check(p and p==sorted(PORT.findall(after[n])),("port drift",n))
        ports[n]=p
        if n in deps:
            check(not CELL.search(before[n]) and not CELL.search(after[n]),n)
            continue
        ref=Counter(EDGE.findall(before[n]))
        check(ref==Counter(EDGE.findall(after[n])),("hierarchy drift",n))
        refs[n]=Counter(child for child,name in ref.elements())
        items=Counter(CELL.findall(after[n]))
        for k,m in items.items():
            check(k in refs[n] or (k.startswith(b'\\') and k.endswith(b'_ASAP7_75t_R')),("unmapped",n,k))
            actual[vername(k)]+=m
        counts[n]=items-refs[n]
    text=Counter(TYPES.findall(gate))
    check(text==actual,("Verilog output",d,text-actual,actual-text))
    return refs,counts,ports,files['mapped.v']


def assemble(root,partial):
    manifest=json.loads((root/'parts.json').read_text())
    table={RAM:{}}
    cells={}
    ports={}
    done={}
    for groupname,meta in manifest['groups'].items():
        d=root/groupname
        if partial and not (d/'done.sha256').exists():continue
        refs,counts,interface,value=group(d,meta)
        check(not set(table).intersection(refs),"repeated module")
        for n,p in interface.items():
            check(ports.setdefault(n,p)==p,("boundary drift",n))
        table.update(refs)
        cells.update(counts)
        done[groupname]=value
        print("AUDITED",groupname,len(refs),flush=True)
    if partial:return
    divider=b'\\groq_native_div_const'
    check(table[TOP][divider]==manifest['divider_instances']==32 and not table[divider],"divider drift")
    original={n:row.copy() for n,row in table.items() if n!=divider}
    del original[TOP][divider]
    total=expand(original)
    total[divider]=32
    full=Counter()
    for n,d in cells.items():
        for t,m in d.items():full[t.decode()[1:]]+=m*total[n]
    merged=root/"groq_native_cluster_mapped.v"
    with merged.open("xb") as dest:
        for groupname,value in done.items():
            data=(root/groupname/'mapped.v').read_bytes()
            check(sha256(data).hexdigest()==value,groupname)
            dest.write(data+b"\n")
    receipt=dict(groups=done,definitions=len(cells),instances_below_top=sum(total.values())-1,
                 divider_instances=total[divider],
                 macros=total[RAM],standard_cells=sum(full.values()),master_counts=full,
                 netlist_sha256=digest(merged),netlist_bytes=merged.stat().st_size)
    (root/'gates.json').write_text(json.dumps(receipt,indent=2)+'\n')
    print("ASSEMBLED",receipt['macros'],receipt['standard_cells'])


if __name__=="__main__":
    assemble(Path(sys.argv[1]),'--partial' in sys.argv[2:])
