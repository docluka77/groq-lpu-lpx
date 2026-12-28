"""Extract native storage subtrees from the full Yosys netlist without remapping."""
from collections import Counter
from pathlib import Path
from hashlib import sha256
import json
import re
import sys

from native_bank_grt import mapped_sram_count, require

TOP = b'groq_native_cluster'
RAM = b'fakeram7_2048x39'
TARGETS = {'imem': ('imem', 512), 'params': ('params', 80), 'kv': ('cache', 64)}
HEADER = re.compile(br"^module (\\\S+|\w+)\s*\(", re.M)
INSTANCE = re.compile(br"^  (\\\S+|[\w$]+) +(?:\\\S+|[\w$]+) +\(", re.M)


def extract(src, out):
    inventory = json.loads((src/'gates.json').read_bytes())
    data = (src/'groq_native_cluster_mapped.v').read_bytes()
    require(sha256(data).hexdigest() == inventory['netlist_sha256'], 'gate SHA')
    bodies = {}
    for match in re.finditer(br'^module .*?^endmodule\n', data, re.S | re.M):
        block = match[0]
        name, = HEADER.findall(block)
        require(name not in bodies, 'duplicate module')
        bodies[name] = block
    require(len(bodies) == inventory['definitions'] == 192, 'definitions')
    graph = {k: Counter(INSTANCE.findall(v)) for k, v in bodies.items()}

    def visit(root):
        seen = {}
        def expand(name):
            if name not in seen:
                counts = Counter()
                for child, number in graph[name].items():
                    if child in graph:
                        for typ, n in expand(child).items():
                            counts[typ] += n * number
                    else:
                        counts[child] += number
                seen[name] = counts
            return seen[name]
        return expand(root), set(seen)

    totals, all_nodes = visit(TOP)
    require(all_nodes == set(graph) and totals.pop(RAM) == inventory['macros'] == 944, 'root')
    require({k.decode(): v for k,v in totals.items()} == inventory['master_counts'], 'inventory')
    breakdown = {}
    for item, n in graph[TOP].items():
        if item not in graph:
            continue
        cnt, _ = visit(item)
        breakdown[item.decode()] = [n, sum(cnt.values())-cnt[RAM], cnt[RAM]]
    print('Top local standard cells', sum(n for k,n in graph[TOP].items() if k not in graph))
    (out/'hierarchy.json').write_text(json.dumps(breakdown, indent=2)+'\n')
    for part, (instance, expected) in TARGETS.items():
        top = ('groq_native_'+part).encode()
        mangled = b'\\' + top + b'$' + TOP + b'.' + instance.encode()
        require(graph[TOP][mangled] == 1, 'root multiplicity')
        cells, keep = visit(mangled)
        require(cells.pop(RAM) == expected, 'macro count')
        dest = out / ('native_'+part)
        dest.mkdir()
        path = dest / (top.decode()+'_mapped.v')
        with path.open('xb') as file:
            for k, block in bodies.items():
                if k in keep:
                    new = block
                    if k == mangled:
                        new = block.replace(b'module '+k+b' ', b'module '+top, 1)
                        require(new.replace(b'module '+top,b'module '+k+b' ',1) == block, 'header')
                    file.write(new)
        require(mapped_sram_count(path,top.decode()) == expected, 'expanded instances')
        receipt = dict(source_sha256=inventory['netlist_sha256'], source_top=mangled.decode(),
                       sha256=sha256(path.read_bytes()).hexdigest(), definitions=len(keep),
                       macros=expected, standard_cells=sum(cells.values()))
        print(part, receipt)
        (dest/'extraction.json').write_text(json.dumps(receipt,indent=2)+'\n')


if __name__ == '__main__':
    extract(Path(sys.argv[1]), Path(sys.argv[2]))
