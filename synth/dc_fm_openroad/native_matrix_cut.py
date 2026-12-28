"""Bind each Formality experiment to the repaired DC matrix hierarchy.

Keep the implementation bytes intact except for the named LPU boundary in
the matrix shell. Verify the ordering of both Verilog packed declarations
and module aliases before flattening the corresponding SV black-box ports.
"""
from collections import Counter
from pathlib import Path
from hashlib import sha256
import sys,json,re
if not __debug__:
    raise RuntimeError("the checks require Python without -O")
parent=Path(sys.argv[1])
source=Path.cwd()
mode=sys.argv[2]
stages=sys.argv[3:]
link='groq_native_lpu_link'
meta=json.loads((source/'mac.json').read_text())
top='groq_linear32_P_PROGRAM1'
gate=source/'mac_dc.v'
assert meta['netlist_sha256']==sha256(gate.read_bytes()).hexdigest()
full=json.loads((source/'assembled.json').read_text())
assert full['expanded_instances']['fakeram7_2048x39']==944
assert full['expanded_instances'][link]==8 and full['expanded_instances'][top]==1
assert all(b in full['blocks'] for b in meta['blocks'])
for f in ('adapter.sv','interconnect.sv','lpu_port.sv'):
    assert Path(f).read_bytes()==(parent/'tap'/f).read_bytes()
assert mode in ('mat','lpu')
root=top if mode=='mat' else link
reach=Counter([root])
for b in reversed(meta['blocks']):
    n=b['design']
    if reach[n] and not (mode=='mat' and n==link):
        for child,c in b['references'].items():reach[child]+=reach[n]*c
assert reach[link]==(8 if mode=='mat' else 1) and reach['fakeram7_2048x39']==32
dimensions={'imem_vliw_bundle_i':144,'pc_slice_o':16,'slice_vliw_bundle_o':144,'pc_row_o':8}
with gate.open('rb') as src,Path('sub.v').open('xb') as out:
    for b in meta['blocks']:
        name=b['design']
        p,=[parent/d/'verilog'/(name+'.v') for d in stages if (parent/d/'verilog'/(name+'.v')).is_file()]
        data=p.read_bytes()
        assert sha256(data).hexdigest()==b['gate_sha256'] and src.read(len(data)+1)==data+b'\n'
        if not reach[name]:continue
        if name==link:
            t=data.decode()
            hdr=t[t.index('module '+link+' ('):].split('\n  wire ',1)[0]
            assert hdr.strip().endswith(';') and 'endmodule' not in hdr and 'assign' not in hdr
            alias,decls=hdr.split(';',1)
            for pin,w in dimensions.items():
                expect=[(str(i//w),str(i%w)) for i in reversed(range(8*w))]
                for part in (alias,decls):
                    assert re.findall(r'\\'+pin+r'\[(\d+)\]\[(\d+)\]',part)==expect,pin
            if mode=='mat': data=(hdr+'\nendmodule\n').encode()
        out.write(data+b'\n')
    assert not src.read()
if mode=='mat':
    s=Path('interconnect.sv').read_text()
    assert s.count(link+' #(')==1 and s.count(') u_lpu (')==1
    start=s.index(link+' #(')
    s=s[:start]+link+' '+s[s.index(') u_lpu (',start)+2:]
    Path('rtl/groq_dragonfly_8chip_cluster.sv').write_text(s)
    ports=Path('adapter.sv').read_text().split('\n) (\n',1)[1].split('\n);',1)[0]
    header='module '+link+' (\n'+ports+'\n);\nendmodule\n'
    for pin,w in dimensions.items():
        header,n=re.subn(r'\[P_NUM_SLICES-1:0\]\[[^]]+\]( +)'+pin+'\\b','['+str(8*w-1)+r':0]\1'+pin,header)
        assert n==1,pin
    for k,v in {'P_NUM_SLICES':8,'P_STREAM_WIDTH':128,'P_MEM_BANKS':4,'P_MEM_ADDR_W':10,'P_MEM_BANK_ID_W':2}.items():
        header=header.replace(k,str(v))
    assert not re.search(r'\bP_\w+',header) and '][' not in header
    Path('adapter.sv').write_text(header)
Path("reach.json").write_text(json.dumps(reach,indent=2)+'\n')
print(mode,'SRAM',reach['fakeram7_2048x39'],'links',reach[link],'SHA',sha256(Path('sub.v').read_bytes()).hexdigest())
