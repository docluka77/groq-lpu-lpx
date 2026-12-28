"""Materialize port aliases at the full native ASAP7 import boundary.

Accept the exact Yosys write_verilog -noattr subset in this map. Keep the
mapped artifact immutable. Check the expanded inventory, invert every edit
and export each affected definition for an independent OpenDB pin check.
"""
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_grt import require, file_hash
from native_gate_storage import HEADER, INSTANCE, RAM, TOP

CELL = b'BUFx2_ASAP7_75t_R'
PREFIX = b'native_feed_'
PCS = rb'\groq_c2c_serdes_pcs$groq_native_cluster.mac.engine.cluster.gen_chip'
EXPECTED = {
    rb'\groq_sram_ecc_secded$groq_native_cluster.cache.stripe[0].mem.gen_secded[0].u_secded': ('ecc', 72),
    rb'\groq_pcie_c2c_dma$groq_native_cluster.mac.engine.cluster.u_cluster_dma': ('dma', 1),
    PCS+b'[0].u_pcs': ('pcs0', 1),
    PCS+b'[1].u_pcs': ('pcs1', 7),
}
PORT = re.compile(rb'^  (input|output) (?:\[(\d+):0\] )?(\w+);', re.M)
ASSIGN = re.compile(rb'^  assign (.+?) = (.+?);\n', re.M)
SELECT = re.compile(rb'(\w+)(?:\[(\d+):(\d+)\])?')
BUF = re.compile(rb'^  BUFx2_ASAP7_75t_R native_feed_(\d+) \(\n'
                 rb'    \.A\((\w+(?:\[\d+\])?)\),\n    \.Y\((\w+(?:\[\d+\])?)\)\n  \);\n', re.M)


def bits(expr, ports, direction):
    name, hi, lo = SELECT.fullmatch(expr).groups()
    mode, width = ports[name]
    require(mode == direction, 'port direction')
    if width == 1:
        require(hi is None, 'scalar select')
        return [name]
    high, low = (int(hi), int(lo)) if hi else (width-1, 0)
    require(0 <= low <= high < width, 'invalid range')
    return [name+b'[%d]' % i for i in range(low, high+1)]


def specification(top):
    # Independent of the order in which write_verilog emits the assignments.
    if top == 'ecc':
        return {b'valid_out': b'valid_in', **{b'codeword_out[%d]' % i: b'data_in[%d]' % i
                                              for i in range(64)}}
    if top == 'dma':
        return {name+b'[%d]' % i: b'dma_payload_data_i[%d]' % i for i in range(128)
                for name in [b'imem_wr_data_o', b'host_mem_w_data_o', b'host_mem_e_data_o']}
    fields = [b'rx_seq_num_o', b'rx_opcode_o', b'rx_hop_cnt_o', b'rx_dst_chip_o']
    return {fields[i//4]+b'[%d]' % (i%4): b'phy_rx_frame_i[%d]' % (128+i) for i in range(16)}


def check(block, top):
    pins = [(int(i), src, dst) for i, src, dst in BUF.findall(block)]
    expected = specification(top)
    require([i for i, _, _ in pins] == list(range(len(expected))), 'buffer index')
    require({y: a for _, a, y in pins} == expected and block.count(PREFIX) == len(expected), 'pin map')
    return pins


def adapt(name, block, root):
    ports = {p: (d, int(w or 0)+1) for d, w, p in PORT.findall(block)}
    aliases = []
    for m in ASSIGN.finditer(block):
        target, source = m.groups()
        if not any(ports.get(w, [None])[0] == b'output' for w in re.findall(rb'\w+', target)):
            continue
        if not any(ports.get(w, [None])[0] == b'input' for w in re.findall(rb'\w+', source)):
            continue
        ys, aa = bits(target, ports, b'output'), bits(source, ports, b'input')
        require(len(ys) == len(aa), 'width mismatch')
        aliases.append((m[0], list(zip(aa, ys))))
    require(bool(aliases) == (name in EXPECTED), 'unexpected input-to-output alias '+str(name))
    if not aliases:
        return block, 0
    top, _ = EXPECTED[name]
    original = block
    edits = []
    count = 0
    for old, pairs in aliases:
        new = b''.join(b'  '+CELL+b' '+PREFIX+b'%d (\n    .A(%s),\n    .Y(%s)\n  );\n' %
                       (count+i, a, y) for i, (a, y) in enumerate(pairs))
        require(block.count(old) == 1, 'ambiguous assignment')
        block = block.replace(old, new)
        edits.append((old, new))
        count += len(pairs)
    pins = check(block, top)
    restored = block
    for old, new in edits:
        restored = restored.replace(new, old)
    require(restored == original, 'edits outside aliases')
    # Rename the top only for the isolated import. Preserve the full map's names.
    header = b'module '+name+b' '
    with (root/(top+'.v')).open('xb') as f:
        require(block.count(header) == 1, 'probe header')
        f.write(block.replace(header, b'module '+top.encode(), 1))
    with (root/(top+'.pins')).open('xb') as f:
        for i, a, y in pins:
            f.write(PREFIX+b'%d %s %s\n' % (i, a, y))
    return block, count


def prepare(src, out):
    from native_output_alias import materialize, census, export_probes
    output_edits = {}
    path = src/'groq_native_cluster_mapped.v'
    inventory = json.loads((src/'gates.json').read_bytes())
    graph = {}
    additions = {}
    dest = out/path.name
    original = sha256()
    with dest.open('xb') as f:
        for group, digest in sorted(inventory['groups'].items()):
            require(re.fullmatch(r'g\d\d', group), 'group name')
            segment = (src/group/'mapped.v').read_bytes()
            require(sha256(segment).hexdigest() == digest and PREFIX not in segment, 'changed group')
            original.update(segment+b'\n')
            offset = 0
            for m in re.finditer(rb'^module .*?^endmodule\n', segment, re.M | re.S):
                block = m[0]
                name, = HEADER.findall(block)
                require(name not in graph, 'duplicate module')
                f.write(segment[offset:m.start()])
                new, n = adapt(name, block, out)
                if n:
                    additions[name] = n
                new, detail = materialize(name, new, PORT, ASSIGN)
                if detail:
                    output_edits[name] = detail
                graph[name] = Counter(INSTANCE.findall(new))
                f.write(new)
                offset = m.end()
            f.write(segment[offset:]+b'\n')
    require(file_hash(path) == original.hexdigest() == inventory['netlist_sha256'], 'original SHA')
    require(len(graph) == inventory['definitions'] == 192 and additions.keys() == EXPECTED.keys(), 'coverage')
    used, cells = Counter(), Counter()

    def visit(name, count=1):
        used[name] += count
        for child, number in graph[name].items():
            if child in graph:
                visit(child, count*number)
            else:
                cells[child] += count*number
    visit(TOP)
    require(set(used) == set(graph) and cells.pop(RAM) == inventory['macros'] == 944, 'hierarchy')
    result = {}
    for name, (top, copies) in EXPECTED.items():
        require(used[name] == copies, 'unexpected multiplicity')
        result[top] = dict(instances=copies, buffers_per_instance=additions[name])
    extra = sum(used[name]*n for name, n in additions.items())
    counts = Counter({k.encode(): v for k, v in inventory['master_counts'].items()})
    alias_counts = census(output_edits, used)
    counts[CELL] += extra + sum(alias_counts.values())
    require(extra == 5192 and cells == counts, 'standard cell drift')
    export_probes(dest, output_edits, graph, HEADER)
    digest = file_hash(dest)
    info = dict(input_sha256=original.hexdigest(), output_sha256=digest, cell=CELL.decode(),
                expanded_buffers=extra, output_buffers=alias_counts,
                total_adapters=extra+sum(alias_counts.values()), standard_cells=sum(cells.values()), macros=944, by_type=result)
    (out/'feedthrough.json').write_text(json.dumps(info, indent=2)+'\n')
    (out/'copied.sha256').write_text(f'{digest}  {dest.name}\n')
    print(json.dumps(info))


if __name__ == '__main__':
    prepare(Path(sys.argv[1]), Path(sys.argv[2]))
