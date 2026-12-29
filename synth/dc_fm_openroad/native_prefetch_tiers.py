"""Split the checked class.db assembly at two actual interfaces for bounded DC link."""
import json
from pathlib import Path
import re
import sys

from native_prefetch_link import check, digest, modules

RAM = 'fakeram7_2048x39'
IMEM = 'groq_native_imem'
CORE = 'groq_native_lpu_link'
ARRAY = 'groq_linear32_P_PROGRAM1'
TOP = 'groq_native_cluster'


def contract(name, body):
    # Preserve the full Verilog-1995 header, including DC named port aliases.
    header = body.split(b'module '+name.encode()+b' (', 1)[1].split(b'endmodule', 1)[0]
    io = re.match(rb'.*?\);(?:\s*(?:input|output|inout)\s+[^;]*;)+', header, re.S)
    check(io and not re.search(rb'^  (?:input|output|inout)\s+', header[io.end():], re.M),
          'partial interface '+name)
    return b'module '+name.encode()+b' ('+io[0]+b'\nendmodule\n'


def partition(base):
    manifest = json.loads(Path('joined.json').read_text())
    buf = Path('groq_native_cluster_dc.v').read_bytes()
    check(digest(buf) == manifest['netlist_sha256'], 'assembly changed')
    start = len(buf)-manifest['unchanged_bytes']
    plans = json.loads((base/'assembled.json').read_text())
    blocks = {IMEM: buf[:start]}
    deps = {IMEM: {RAM:512}}
    for block in plans['blocks']:
        k = block['design']
        if k in manifest['replaced']:
            continue
        end = buf.find(b'/////////////////////////////////////////////////////////////', start+200)
        if end < 0:
            end = len(buf)
        body = buf[start:end]
        check(digest(body[:-1]) == block['gate_sha256'], 'partition bytes '+k)
        blocks[k] = body
        deps[k] = block['references']
        start = end
    check(start == len(buf) and b''.join(blocks.values()) == buf, 'missing source')
    covered = set()
    result = {}
    for name, root, cut, expected in [('core', CORE, None, 32),
                                      ('array', ARRAY, CORE, 32),
                                      ('parent', TOP, ARRAY, 656)]:
        seen = set()

        def expand(k):
            if k == RAM:
                return 1, 0
            if k == cut:
                return 0, 1
            seen.add(k)
            totals = [(n, expand(child)) for child, n in deps[k].items()]
            return tuple(sum(n * counts[i] for n, counts in totals) for i in range(2))

        nram, ncut = expand(root)
        check(nram == expected and ncut == {CORE:0, ARRAY:8, TOP:1}[root], root)
        covered.update(seen)
        work = Path(name)
        work.mkdir()
        raw = b''.join(b for k,b in blocks.items() if k in seen)
        stub = contract(cut, blocks[cut]) if cut else b''
        (work/'mapped.v').write_bytes(raw+stub)
        (work/'settings.tcl').write_text(
            f'set top {root}\nset child {{{cut or ""}}}\nset nram {nram}\nset ncut {ncut}\n')
        result[name] = dict(root=root, cut=cut, nram=nram, ncut=ncut,
                            designs=len(modules(raw)), netlist=digest(raw+stub),
                            interface=digest(stub) if stub else None)
    check(covered == set(blocks) and len(modules(buf)) == manifest['definitions'], 'design loss')
    check(result['parent']['nram'] + result['parent']['ncut'] * (result['array']['nram'] +
          result['array']['ncut'] * result['core']['nram']) == manifest['expanded_sram'], 'SRAM loss')
    return result


if __name__ == '__main__':
    print(json.dumps(partition(Path(sys.argv[1])), indent=2))
