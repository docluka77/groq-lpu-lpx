"""Build a symmetric outer comparison from the full DC hierarchy.

Check every original block and all seven prior leaf proofs. Within a new
workspace retain only declarations at the matrix and logic boundaries.
"""
from pathlib import Path
import hashlib, json, sys, re
from collections import Counter

if not __debug__:
    raise RuntimeError("verification requires assertions")
parent=Path(sys.argv[1])
stages=sys.argv[5:]
full=Path(sys.argv[2])
top='groq_native_cluster'
cut='groq_linear32_P_PROGRAM1'
leaves={'groq_native_rows':50,'groq_native_rows_W8':12,'groq_q12_exp':16,'groq_q12_div':16,'groq_vxm_q12_lane':16,'groq_q12_root':1}
sxm='groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512'
leaves[sxm]=1
cuts=set(leaves)|{cut}
meta=json.loads((Path('assembled.json')).read_text())
assert meta['netlist_sha256']==hashlib.sha256(full.read_bytes()).hexdigest()
blocks=meta['blocks']
assert blocks[-1]['design']==top and blocks[-1]['references'][cut]==1
live=Counter([top])
for b in reversed(blocks):
    k=b['design']
    if live[k] and k not in cuts:
        for child,n in b['references'].items():live[child]+=n*live[k]
assert live[cut]==1 and live['fakeram7_2048x39']==656
for n,expected in leaves.items():
    assert live[n]==expected
    root=Path(sys.argv[4 if n==sxm else 3])/n
    assert "Verification SUCCEEDED" in (root/'fm.log').read_text()
    assert "No unmatched points." in (root/'unmatched.rpt').read_text()
    b,=[b for b in blocks if b['design']==n]
    hashes = [line.split(maxsplit=1) for line in (root/'inputs.sha256').read_text().splitlines()]
    gates = [digest for digest,filename in hashes if Path(filename).name == n+'.v']
    assert gates == [b["gate_sha256"]], n
out=Path("outer.v")
with out.open('xb') as dst,full.open('rb') as orig:
    for b in blocks:
        k=b['design']
        f,=[parent/stage/'verilog'/(k+'.v') for stage in stages if (parent/stage/'verilog'/(k+'.v')).exists()]
        s=f.read_bytes()
        assert hashlib.sha256(s).hexdigest()==b['gate_sha256']
        assert orig.read(len(s)+1)==s+b'\n'
        if not live[k]:continue
        if k in cuts:
            text=s.decode()
            header=text[text.index('module '+k+' ('):].split('\n  wire ',1)[0]
            assert header.strip().endswith(';') and 'endmodule' not in header and 'assign' not in header
            if k==cut:
                order=[(str(i//32),str(i%32)) for i in reversed(range(1024))]
                alias,decls=header.split(';',1)
                for section in (alias,decls):
                    assert re.findall(r"\\dots_o\[(\d+)\]\[(\d+)\]",section)==order
            s=(header+'\nendmodule\n').encode()
        dst.write(s+b'\n')
    assert not orig.read()
p=Path('rtl/groq_linear32.sv')
header=p.read_text().split('\n);',1)[0]
old='module groq_linear32 #(parameter bit P_PROGRAM=0) ('
assert header.count(old)==1
assert header.count('output logic [31:0][31:0] dots_o,')==1
header=header.replace('output logic [31:0][31:0] dots_o,','output logic [1023:0] dots_o,')
p.write_text(header.replace(old,'module '+cut+' (')+'\n);\nendmodule\n')
p=Path('rtl/groq_native_cluster.sv')
s=p.read_text()
u='groq_linear32 #(.P_PROGRAM(1)) mac('
assert s.count(u)==s.count('groq_linear32')==1
v='groq_native_rows #(.W(8)) block_rf('
assert s.count(v)==1 and s.count('groq_native_rows block_rf(')==5
assert s.count('wire [31:0][31:0] dots;')==1 and s.count('.dots_o(dots)')==1
sx='groq_sxm_slice #(.P_ELEM_BITS(32),.P_STREAM_WIDTH(512)) sxm('
assert s.count(sx)==1 and s.count('groq_sxm_slice')==1
s=s.replace(sx,sxm+' sxm(')
p.write_text(s.replace(u,cut+' mac(').replace(v,'groq_native_rows_W8 block_rf('))
p=Path('rtl/groq_native_rows.sv')
h=p.read_text().split('\n);',1)[0]+'\n);\nendmodule\n'
orig='module groq_native_rows #(parameter int W=32)('
assert h.count(orig)==1 and h.count('16*W')==2
p.write_text(h.replace(orig,'module groq_native_rows(').replace('16*W','16*32')+
             h.replace(orig,'module groq_native_rows_W8(').replace('16*W','16*8'))
for name in sorted(leaves):
    if name.startswith('groq_native_rows'): continue
    if name==sxm:
        p=Path('rtl/groq_sxm_slice.sv')
        s=p.read_text()
        h=s.split('module groq_sxm_slice #(',1)[1].split('\n) (\n',1)[1].split('\n);',1)[0]
        assert h.count('P_STREAM_WIDTH')==3
        p.write_text('module '+name+' (\n'+h.replace('P_STREAM_WIDTH','512')+'\n);\nendmodule\n')
        continue
    p=Path('rtl/'+name+'.sv')
    s=p.read_text()
    assert s.count('module '+name+'(')==1
    p.write_text(s.split('\n);',1)[0]+'\n);\nendmodule\n')
Path('live.json').write_text(json.dumps(live,indent=2)+'\n')
print('OUTER_BIND',cut,live[cut],'SRAM',live['fakeram7_2048x39'])
