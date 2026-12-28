"""Verify all IMEM write padding against routed Verilog and check_setup."""
import json
from pathlib import Path
import re
import sys
from native_bank_receipt import require, single, digest


def check(root):
    netlist = (root/'routed_netlist.v').read_text()
    require(not re.search(r'\b(?:zero_|one_)\b',netlist),'unmaterialized literal')
    ties = {}
    for typ,pin,num in [('TIELO','L',1589),('TIEHI','H',952)]:
        values = re.findall(r'^\s*'+typ+r'x1_ASAP7_75t_R\s+\S+\s+\(\.'+pin+r'\((\w+)\)\);',netlist,re.M)
        require(len(values)==len(set(values))==num,typ)
        ties[pin]=set(values)
    require(not ties['L'] & ties['H'],'polarity')
    expected={f'banks[{b}].bank/hard.depth[{d}].width[{w}].ram':w
              for b in range(8) for d in range(16) for w in range(4)}
    macs = re.findall(r'^\s*fakeram7_2048x39\s+\\(\S+)\s+\((.*?)\);',netlist,re.M|re.S)
    require(len(macs)==512,'instance count')
    seen=set()
    pins=set()
    for name,body in macs:
        lane=expected.pop(name)
        data=single(r'\.wd_in\(\{([^}]+)\}\)',body).split(',')
        require(len(data)==39,name)
        for i,net in enumerate(reversed(data)):
            net=net.strip()
            if lane!=3 or i<27:
                require(net not in ties['L'] and net not in ties['H'],name)
            else:
                require(net in ties['L'] and net not in seen, (name,net))
                seen.add(net)
                pins.add(f'{name}/wd_in[{i}]')
    require(not expected and len(pins)==len(seen)==1536,'missing padding')
    report=(root/'setup_coverage.rpt').read_text().splitlines()
    require(report[0]=='Warning: There are 1536 unconstrained endpoints.' and len(report)==1537
            and {l.strip() for l in report[1:]}==pins,'check_setup mismatch')
    return dict(macros=512,active_data_pins=18432,padding_pins=len(pins),
                direct_unique_low_drivers=len(seen),other_unconstrained=0,
                file_hashes={f:digest(root/f) for f in ['routed_netlist.v','setup_coverage.rpt']})


if __name__=='__main__':
    print(json.dumps(check(Path(sys.argv[1])),indent=2))
