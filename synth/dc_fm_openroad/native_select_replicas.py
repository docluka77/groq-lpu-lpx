"""Localize high-fanout select drivers in the checked LPU and KV maps."""
from collections import Counter, defaultdict
from pathlib import Path
from hashlib import sha256
import json,re,sys
cell = re.compile(r'^  (\w+)_ASAP7_75t_R (\w+) \(\n(.*?)^  \);\n',re.M|re.S)
pin = re.compile(r'\.(\w+)\(([^)]+)\)')
def require(b,k):
    if not b:raise ValueError(k)
def build(text,step):
    top,=re.findall(r'^module groq_native_(?:lmem(?:7w)?|kv)\(.*?^endmodule',text,re.S|re.M)
    iskv=top.startswith('module groq_native_kv')
    require('local_sel' not in top and step>0,'invalid map')
    defs={}
    for m in cell.finditer(top):
        pins=dict(pin.findall(m[3]))
        if m[1].startswith('DFF'):
            port='QN'
        else:port='Y'
        require(pins[port] not in defs, m[2])
        defs[pins[port]]=m
    roots=[y for y,m in defs.items() if m[1].startswith('DFF') and
           (iskv and y!='_1750_' or not iskv and '.D(rd_req_bank[' in m[3])]
    require(len(roots)==(6 if iskv else 2),'bank registers')
    drivers=roots[:]
    for y,m in defs.items():
        if m[1].startswith(('INV','AND2')) and top.count('('+y+')')>100:
            if all(val in roots for k,val in pin.findall(m[3]) if k!='Y'):
                drivers.append(y)
    require(len(drivers)==(10 if iskv else 4),'decode network')
    nets=set(drivers)
    def inputs(m):
        return [val for k,val in pin.findall(m[3]) if k not in ('Y','QN') and val in nets]
    consumers=defaultdict(list)
    for m in cell.finditer(top):
        for y in inputs(m):consumers[y].append(m[2])
    for y in nets:
        require(top.count('('+y+')')==len(consumers[y])+1,'unparsed '+y)
    internals={defs[y][2] for y in drivers}
    names={}
    wires=[]
    new=[]
    origins={}
    def clone(y,g):
        if g==0:return y
        if (y,g) in names:return names[y,g]
        m=defs[y]
        z='local_sel_'+str(drivers.index(y))+'_'+str(g)
        names[y,g]=z
        wires.append('  wire '+z+';\n')
        s=m[0].replace(' '+m[2]+' (',' drv_'+z+' (').replace('('+y+')','('+z+')')
        for a in inputs(m):
            s=s.replace('('+a+')','('+clone(a,g)+')')
        new.append(s)
        origins['drv_'+z]=m[2]
        return z
    n=Counter()
    def replace(m):
        s=m[0]
        if m[2] not in internals:
            for y in inputs(m):
                group=n[y]//step
                n[y]+=1
                s=s.replace('('+y+')','('+clone(y,group)+')')
        return s
    body=cell.sub(replace,top)
    extra=''.join(wires+new)
    out=body.replace('endmodule',extra+'endmodule')
    # Collapse replica outputs and prove all original cell pins identical.
    # Check cloned cells independently, including both asynchronous controls.
    reverse={v:k[0] for k,v in names.items()}
    def collapse(s):
        return re.sub(r'local_sel_\d+_\d+',lambda m:reverse[m[0]],s)
    require(collapse(body)==top,'changed original pins')
    for s in new:
        m=cell.fullmatch(s)
        orig=origins[m[2]]
        require(collapse(s.replace(' '+m[2]+' (',' '+orig+' ('))==
                defs[reverse[m[2][4:]]][0],'bad driver clone')
    root_loads=Counter(v for m in cell.finditer(out) for k,v in pin.findall(m[3])
                       if k not in ('Y','QN') and (v in nets or v in reverse))
    require(set(root_loads)==nets|set(reverse),'dangling select')
    return text.replace(top,out),dict(group=step,driver_copies=len(new),register_copies=sum('  DFF' in s for s in new),
            original_max_fanout=max(map(len,consumers.values())),new_max_fanout=max(root_loads.values()),
            checked_source_pins=sum(n.values()),drivers=drivers)
if __name__=='__main__':
    src,dst=map(Path,sys.argv[1:3])
    new,rec=build(src.read_text(),int(sys.argv[3]))
    with dst.open('x') as f:f.write(new)
    rec.update(source=sha256(src.read_bytes()).hexdigest(),result=sha256(dst.read_bytes()).hexdigest())
    print(json.dumps(rec,indent=2))
