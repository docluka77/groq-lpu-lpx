"""Replace only the proven native fetch subtree in the checked DC assembly."""
import hashlib
import json
from pathlib import Path
import re
import sys

def check(v, why):
    if not v:
        raise ValueError(why)

def digest(b):
    return hashlib.sha256(b).hexdigest()

def modules(buf):
    m = re.findall(rb'^[ \t]*module\s+(\S+)\s*\(', buf, re.M)
    check(len(m) == len(set(m)) == buf.count(b'endmodule'), 'duplicate definition')
    return set(m)

def rebuild(base, ref, mapped):
    top = 'groq_native_cluster'
    name = 'groq_native_imem'
    bank = 'groq_banked_sram_W144_AW15'
    macro = 'fakeram7_2048x39'
    repo = Path(__file__).resolve().parents[2]
    raw = (base/'assembled.json').read_bytes()
    check(digest(raw) == '0bed297f0ab644fee40eeec8bd1d05f9d78b6a8cad68c273ef3359e8830dd76d',
          'requires original checked assembly')
    plan = json.loads(raw)
    sources = (repo/'uvm_tb/vcs/native_layer/dut.f').read_text().splitlines()
    sources += ['rtl/groq_'+k+'.sv' for k in ('banked_sram','switch_elastic','mxm_zero_select')]
    hashes = {}
    for k in sources:
        if k.startswith('+'):
            continue
        hashes[k] = digest((repo/k).read_bytes())
        if k.endswith('/groq_pcie_c2c_dma.sv'):
            check(digest((ref/k).read_bytes()) == '4487ef711e6acd7f3c60f20bb8021af6bc0d4150b2b69cbe894e4672266d6a5c'
                  and hashes[k]=='6faf7f9f50026073174926144f60985c369680f7b67c37de02b09a868f70a947',
                  'DMA proof no longer applies')
        else:
            other = mapped if k.endswith('/groq_native_imem.sv') else ref
            check(hashes[k] == digest((other/k).read_bytes()), 'changed '+k)
    for k in ['rtl/groq_pkg.sv','rtl/groq_banked_sram.sv']:
        check(hashes[k] == digest((mapped/k).read_bytes()), 'stale '+k)
    old = (base/(top+'_dc.v')).read_bytes()
    check(digest(old) == plan['netlist_sha256'], 'stale parent')
    dropped = {name, bank, 'groq_icu_slice'}
    check({k:plan['expanded_instances'][k] for k in dropped} ==
          {name:1,bank:8,'groq_icu_slice':1}, 'shared child')
    retained = []
    offset = 0
    for blk in plan['blocks']:
        k = blk['design']
        end = old.find(b'/////////////////////////////////////////////////////////////',offset+200)
        if end < 0:
            end = len(old)
        body = old[offset:end]
        check(body.endswith(b'\n') and digest(body[:-1]) == blk['gate_sha256'], k+' hash')
        offset = end
        if k not in dropped:
            retained.append(body)
            check(not (set(blk['references']) & dropped) or
                  (k == top and blk['references'].get(name)==1), k+' dependency')
        elif k == name:
            pins = re.findall(rb'\\slots_o\[(\d+)\]\[(\d+)\]',body.split(
                b'module groq_native_imem (',1)[1].split(b');',1)[0])
            check([int(i)*144+int(j) for i,j in pins]==list(reversed(range(1152))),
                  'old port order')
    check(offset == len(old) and len(retained)==40, 'partition loss')
    keep = b''.join(retained)
    gates = (mapped/'dc'/('groq_native_imem_dc.v')).read_bytes()
    check(gates.count(b'module fakeram7_2048x39 (')==1, 'SRAM contract')
    new = re.sub(rb'^module fakeram7_2048x39 \(.*?^endmodule',b'',gates,flags=re.M|re.S)
    check(b'output [1151:0] slots_o;' in new and b'input [143:0] data_i;' in new, 'new width')
    defs = modules(new)
    instances = re.findall(rb'^  (groq_banked_sram_W144_AW15_\d+)\s+',new,re.M)
    check(sorted(instances)==sorted((bank+'_'+str(i)).encode() for i in range(8))
          and set(instances)<=defs and len(re.findall(rb'^  fakeram7_2048x39\s',new,re.M))==512,
          'new SRAM multiplicity')
    check(not (modules(keep)&defs) and not re.search(rb'^\s*(GTECH_|\$_|SEQGEN|SELECT_OP)',new,re.M),
          'name collision or unmapped cells')
    merged = new + b'\n' + keep
    with Path(top+'_dc.v').open('xb') as dst:
        dst.write(merged)
    return dict(base=plan['netlist_sha256'], retained_partitions=40, replaced=sorted(dropped),
                unchanged_bytes=len(keep), new_subtree_sha256=digest(gates),
                netlist_sha256=digest(merged), definitions=len(modules(merged)), rtl=hashes,
                expanded_sram=plan['expanded_instances'][macro]-512+len(instances)*64)

if __name__ == '__main__':
    print(json.dumps(rebuild(*map(Path,sys.argv[1:])),indent=2))
