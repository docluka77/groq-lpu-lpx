"""Validate physical pin moves and transparent buffer edits in the LPU MEM export."""
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import digest, require


def signature(netlist):
    text=netlist.read_text()
    interface=text.split(" wire ",1)[0]
    require(text.startswith("module groq_native_lmem (") and not re.search(r"^\s*assign\b",text,re.M),
            "unexpected netlist")
    cells={}
    buffers={}
    inst=re.compile(r"^ (\w+)\s+(\S+)\s+\((.*?)\);",re.M|re.S)
    port=re.compile(r"\.(\w+)\(([^()]*)\)")
    matches=inst.findall(text)
    require(len(matches)==text.count("_ASAP7_75t_R ")+16,"unparsed cells")
    for cell,name,body in matches:
        require(not port.sub("",body).replace(",","").strip(),"pins "+name)
        terms={k:v.strip() for k,v in port.findall(body)}
        require(len(terms)==len(port.findall(body))>0,"repeated pin "+name)
        if cell.startswith("BUFx") and "Y" in terms:
            require(set(terms)=={"Y","A"} and terms["Y"] not in buffers,"buffer "+name)
            buffers[terms["Y"]]=terms["A"]
        else:
            require((cell,name) not in cells,"duplicate "+name)
            cells[cell,name]=terms
    def trace(signal):
        visited=set()
        while signal in buffers:
            require(signal not in visited,"buffer cycle")
            visited.add(signal)
            signal=buffers[signal]
        return signal
    for key in buffers:
        trace(key)
    pins={}
    for (cell,name),terms in cells.items():
        for key,value in terms.items():
            pins[cell,name,key]=re.sub(r"[^,{}\s]+",lambda m:trace(m[0]),value)
    for i in range(128):
        name=f"stream_out_data[{i}]"
        pins["port",name,""]=trace(name)
    require(" output [127:0] stream_out_data;" in interface,"read width")
    return interface,pins,buffers


def check(base,eco):
    a,x,u=signature(base/"routed_netlist.v")
    b,y,v=signature(eco/"routed_netlist.v")
    require(a==b and x.keys()==y.keys(),"changed interface or pins")
    delta=[key for key in x if x[key]!=y[key]]
    require(not delta,"logic difference "+str(delta[:3]))
    require(len(u)-len(v)==63,"wrong buffer change")
    pins={}
    for line in (eco/"ports.txt").read_text().splitlines():
        k,layer,*rest,status=line.split()
        require(k not in pins and status in ("PLACED","FIRM","LOCKED"),"pin "+k)
        pins[k]=(layer,*map(int,rest))
    require(len(pins)==746,"pin coverage")
    for i in range(64,96):
        key=f"stream_out_data[{i}]"
        pos=211968+96*(i-64)
        require(pins[key]==("M4",242916,pos,243000,pos+24),key)
        for k,(layer,x0,y0,x1,y1) in pins.items():
            if k!=key and layer=="M4" and x1>=242916:
                require(y1<=pos-72 or y0>=pos+96,"nearby pin "+k)
    return dict(base=digest(base/"routed_netlist.v"),eco=digest(eco/"routed_netlist.v"),
                connections=len(x),digest=sha256(json.dumps(sorted(x.items())).encode()).hexdigest(),
                removed_buffers=len(u)-len(v),east_m4_outputs=32,ports_sha256=digest(eco/"ports.txt"))


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
