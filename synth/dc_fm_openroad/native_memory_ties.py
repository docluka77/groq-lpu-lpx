"""Trace *all* uncovered native MEM/KV pins to actual low tie drivers."""
from pathlib import Path
from hashlib import sha256
import json,re,sys
from native_bank_receipt import require

def check(run):
    route=json.loads((run/'route.json').read_text())
    v=(run/'routed_netlist.v').read_text()
    rpt=(run/'setup_coverage.rpt').read_text().splitlines()
    kv=route['top']=='groq_native_kv'
    n=64 if kv else 16
    require(route['top'] in ('groq_native_kv','groq_native_lmem','groq_native_lmem7w')
            and route['macros']==n, 'wrong top or SRAM count')
    portbits=range(7 if kv else 10,11)
    drivers=re.findall(r'^ TIELOx1_ASAP7_75t_R (\S+)\s+\(\.L\((\S+)\)\);',v,re.M)
    lows={net:cell for cell,net in drivers}
    require(len(lows)==len(drivers),'duplicate tie')
    banks=re.findall(r'^ fakeram7_2048x39 \\(\S+)\s+\((.*?)\);',v,re.M|re.S)
    require(len(banks)==len({k for k,_ in banks})==n,'missing memory')
    proof={}
    for name,pins in banks:
        for port,width in [('addr_in',11),('wd_in',39)]:
            data,=re.findall(r'\.'+port+r'\(\{(.*?)\}\)',pins,re.S)
            nets=[net.strip() for net in reversed(data.split(','))]
            require(len(nets)==width,'bus width '+name)
            for i,net in enumerate(nets):
                expected=(i in portbits) if port=='addr_in' else (name.endswith('_hi') and i>=33)
                require((net in lows)==expected, name+'/'+port+'['+str(i)+']')
                if expected:
                    proof[f'{name}/{port}[{i}]']=lows[net]
    count=n*(len(portbits)+3)
    require(len(proof)==len(set(proof.values()))==count,'incomplete or shared low drivers')
    require(rpt==[f'Warning: There are {count} unconstrained endpoints.']+rpt[1:] and
            len(rpt)==count+1 and set(line.strip() for line in rpt[1:])==set(proof),
            'unexplained STA coverage')
    digest=sha256(json.dumps(proof,sort_keys=True).encode()).hexdigest()
    return dict(low_pins=count,high_padding=n*3,address_padding=n*len(portbits),
                unclassified=0,pin_driver_sha256=digest,
                routed_sha256=sha256(v.encode()).hexdigest())
if __name__=='__main__':
    print(json.dumps(check(Path(sys.argv[1])),indent=2))
