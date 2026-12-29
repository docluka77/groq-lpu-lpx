"""Rebind the checked 18-group ASAP7 design to the pipelined IMEM and count every leaf."""
from collections import Counter
from functools import lru_cache
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_grt import file_hash, require
from native_gate_storage import HEADER, INSTANCE, RAM, TOP
from native_imem_slot import BANK, distribute, split

IMEM = br'\groq_native_imem$groq_native_cluster.imem'
ICU = br'\groq_icu_slice$groq_native_cluster.imem.icu'
SLOT = BANK.encode()


def ports(block):
    items = re.findall(br'^  ((?:input|output) (?:\[\d+:0\] )?\w+);$',block,re.M)
    require(len(items)==len(set(items)), 'duplicate pin declaration')
    return sorted(items)


def expand(graph):
    active = set()
    @lru_cache(None)
    def visit(name):
        require(name not in active, 'recursive hierarchy')
        active.add(name)
        cells = rams = 0
        for child,n in graph[name].items():
            if child in graph:
                x,y = visit(child)
                cells += x*n
                rams += y*n
            elif child == RAM:
                rams += n
            else:
                require(child.endswith(b'_ASAP7_75t_R'), 'unknown cell '+repr(child))
                cells += n
        active.remove(name)
        order.append(name)
        return cells,rams
    order = []
    total = visit(TOP)
    require(len(order)==len(graph), 'unreachable definition')
    inst = Counter({TOP:1})
    for k in reversed(order):
        for t,n in graph[k].items():
            if t in graph:
                inst[t] += n*inst[k]
    blocks = {k.decode():dict(cells=visit(k)[0],macros=visit(k)[1],instances=inst[k])
              for k in order}
    return total, blocks


def build(source, prepared, imem, mapped, dest):
    ref = source/'inputs.sha256'
    require(file_hash(ref)=='ff75967afd560d0b2d33cf18f255d8dcf0ab34067dcbadd92da1b61d7717a159',
            'original source list')
    repo=Path(__file__).resolve().parents[2]
    for line in ref.read_text().splitlines():
        digest,k=line.split(None,1)
        if k.endswith('.sv') and k!='rtl/groq_native_imem.sv':
            if k=='rtl/groq_pcie_c2c_dma.sv':
                require(digest=='4487ef711e6acd7f3c60f20bb8021af6bc0d4150b2b69cbe894e4672266d6a5c','old DMA')
                digest='6faf7f9f50026073174926144f60985c369680f7b67c37de02b09a868f70a947'
            require(digest==file_hash(repo/k),'stale RTL '+k)
    parent=mapped/'parent.v'
    stamps={Path(k).name:v for v,k in (s.split(None,1) for s in (mapped/'map.sha256').read_text().splitlines())}
    for f in [parent,repo/'rtl/groq_native_imem.sv',repo/'rtl/groq_banked_sram.sv',repo/'rtl/groq_pkg.sv']:
        require(file_hash(f)==stamps[f.name], 'stale prefetch map '+f.name)
    src=prepared/'groq_native_cluster_mapped.v'
    original=file_hash(src)
    require(original=='6a2bd8651f0c932f27114be11868534240856cc30086e21c1d6bba7740bf1eb6',
            'requires checked input and output adapters')
    slot,rest=split(imem)
    oldslot=slot.replace('groq_native_slot',BANK,1).encode()
    slot=distribute(slot).replace('groq_native_slot',BANK,1).encode()
    fresh=parent.read_bytes().split(b'\nmodule ',1)[1]
    require(fresh.startswith(b'groq_native_imem(') and fresh.count(b'  groq_native_slot ')==8,'wrong parent')
    fresh=b'module '+IMEM+b' '+fresh[len(b'groq_native_imem'):]
    fresh=fresh.replace(b'  groq_native_slot ',b'  '+SLOT+b' ')
    graph={}
    output=dest/'groq_native_cluster_mapped.v'
    new={}
    # Split at module boundaries. Only the repeatable bank and its direct parent change.
    with output.open('xb') as out:
        for fragment in src.read_bytes().split(b'\nmodule ')[1:]:
            body=b'module '+fragment.split(b'endmodule',1)[0]+b'endmodule\n'
            name,=HEADER.findall(body)
            require(name not in graph, 'duplicate definition')
            graph[name]=Counter(INSTANCE.findall(body))
            updated=body
            if name==TOP:
                pinlist,=re.findall(re.escape(IMEM)+br'  imem \((.*?)\n  \);',body,re.S)
                pins=re.findall(br'^    \.(\w+)\(',pinlist,re.M)
                require(sorted(pins)==sorted(v.split()[-1] for v in ports(fresh)), 'top IMEM connection')
            if name==SLOT:
                require(oldslot==body, 'old slot differs')
                updated=slot
            elif name==IMEM:
                old_parent=body.replace(b'module '+IMEM+b' ',b'module groq_native_imem',1)
                require(old_parent.decode().strip() in rest and len(ports(body))==13
                        and ports(body)==ports(fresh), 'IMEM boundary')
                updated=fresh
            if updated!=body:
                new[name]=Counter(INSTANCE.findall(updated))
            out.write(updated)
    require(len(graph)==192 and set(new)=={IMEM,SLOT},'unexpected update')
    old, prev=expand(graph)
    require(old==(15333633,944) and prev[ICU.decode()]['instances']==9,'unexpected source inventory')
    graph.update(new)
    total, blocks=expand(graph)
    require(total[1]==944 and blocks[ICU.decode()]['instances']==8 and
            blocks[SLOT.decode()]['instances']==8 and blocks[IMEM.decode()]['macros']==512,
            'incorrect sharing or macro loss')
    for k,b in prev.items():
        if k not in [x.decode() for x in (ICU,IMEM,SLOT,TOP)]:
            require(blocks[k]==b, 'changed unrelated block '+k)
    result=dict(source_sha256=original,netlist_sha256=file_hash(output),
                mapped_prefetch_sha256=file_hash(parent),definitions=len(graph),
                standard_cells=total[0],macros=total[1],lpu_icu_instances=8,slot_instances=8,
                top_children={k.decode():dict(blocks[k.decode()],direct=n)
                              for k,n in graph[TOP].items() if k in graph})
    (dest/'hierarchy.json').write_text(json.dumps(blocks,indent=2)+'\n')
    return result

if __name__=='__main__':
    print(json.dumps(build(*map(Path,sys.argv[1:])),indent=2))
