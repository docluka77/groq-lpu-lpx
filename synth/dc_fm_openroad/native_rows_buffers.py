"""Compare the labeled row netlists modulo transparent buffers only."""
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import require, digest


def normalize(path):
    text=path.read_text()
    prefix=text.split(" wire ",1)[0]
    require(prefix.startswith("module groq_native_rows (") and
            len(re.findall(r"^module ",text,re.M))==1 and
            not re.search(r"^\s*assign\b",text,re.M), "unexpected netlist")
    inst=re.compile(r"^ (\w+_ASAP7_75t_R) (\S+) \((.*?)\);",re.M|re.S)
    port=re.compile(r"\.(\w+)\(([^\s(),]+)\)")
    pred={}
    cells={}
    names=set()
    sources=set()
    for t,n,body in inst.findall(text):
        require(n not in names and not port.sub("",body).replace(",","").strip(),n)
        names.add(n)
        pins=dict(port.findall(body))
        require(len(pins)==len(port.findall(body))>0,"pins "+n)
        if "Y" in pins or "QN" in pins:
            out=pins.get("Y",pins.get("QN"))
            require(out not in sources, "driver "+out)
            sources.add(out)
        if t.startswith("BUFx") and "Y" in pins:
            require(set(pins)=={"A","Y"},n)
            pred[pins["Y"]]=pins["A"]
        else:
            cells[n]=(t,pins)
    require(len(names)==text.count("_ASAP7_75t_R ") and len(names)>42000,"missed cell")
    def trace(net):
        seen=set()
        while net in pred:
            require(net not in seen,net)
            seen.add(net)
            net=pred[net]
        return net
    for k in pred:
        trace(k)
    pins={}
    for n,(t,terms) in cells.items():
        for k,v in terms.items():
            pins[n,t,k]=trace(v)
    for i in range(512):
        name=f"data_o[{i}]"
        pins["out",name,""]=trace(name)
    return prefix, pins, len(pred)


def check(base,new):
    a,x,n=normalize(base)
    b,y,m=normalize(new)
    require(a==b and x==y,"non-buffer connectivity changed")
    sig=sha256(json.dumps(sorted(x.items())).encode()).hexdigest()
    return dict(base=digest(base),eco=digest(new),before=n,after=m,checked_terms=len(x),sha256=sig)


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
