"""Extract every distinct SRAM subtree under the mapped linear32 engine.

Read the exact hierarchical import (including the ECC port adapters).
Keep instance placement outside this check. Shared definitions do not
justify extrapolating timing to the parent or to other instances.
"""
from collections import Counter
from pathlib import Path
import json
import re
import sys

from native_gate_storage import HEADER, RAM, TOP
from native_bank_grt import mapped_sram_count, require, file_hash
from native_cluster_import import CELL, PREFIX

TAG = "groq_native_cluster.mac.engine."
MEM = "\\groq_mem_slice$"+TAG+"cluster.gen_chip"
TYPES = {
    "kernel": ("\\groq_banked_sram$"+TAG+"compiled.kernel[0].bank", 4),
    "lmem": (MEM+"[0].u_lpu.u_mem_e", 16),
    "lmem7w": (MEM+"[7].u_lpu.u_mem_w", 16),
}
INST = re.compile(rb"^  (\\\S+|[\w$]+) +(\\\S+|[\w$]+) +\(", re.M)


def paths():
    result = {"kernel": {f"mac/engine/compiled.kernel[{i}].bank" for i in range(8)},
              "lmem": set(), "lmem7w": set()}
    for i in range(8):
        for side in ("w", "e"):
            kind = "lmem7w" if (i, side) == (7, "w") else "lmem"
            result[kind].add(f"mac/engine/cluster/gen_chip[{i}].u_lpu/u_mem_{side}")
    return result


def extract(src, prepared, out):
    name = "groq_native_cluster_mapped.v"
    receipt = json.loads((prepared/"feedthrough.json").read_text())
    census = json.loads((src/"gates.json").read_text())
    require(receipt["input_sha256"] == file_hash(src/name) == census["netlist_sha256"]
            and receipt["output_sha256"] == file_hash(prepared/name)
            and receipt["expanded_buffers"] == 5192 and receipt["total_adapters"] == 10335, "import digest")
    nodes, cells, adapters = {}, {}, {}
    parts = {key.encode(): part for part, (key, _) in TYPES.items()}
    # Keep only offsets and graph metadata for the large non-memory definitions.
    edges, offsets = {}, {}
    import mmap
    with (prepared/name).open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
        for m in re.finditer(rb"^module .*?^endmodule\n", data, re.M | re.S):
            block = m[0]
            key, = HEADER.findall(block)
            require(key not in offsets, "duplicate definition")
            offsets[key] = m.span()
            edges[key] = {}
            cells[key] = Counter()
            adapters[key] = 0
            for inst in INST.finditer(block):
                kind, child = inst.groups()
                if kind.endswith(b"_ASAP7_75t_R") or kind == RAM:
                    cells[key][kind] += 1
                    adapters[key] += int(kind == CELL and child.startswith((PREFIX, b"native_out_")))
                else:
                    child = child.lstrip(b"\\").decode()
                    require(child not in edges[key], "duplicate child")
                    edges[key][child] = kind
        require(len(offsets) == census["definitions"] == 192, "definitions")
        actual = {part: set() for part in TYPES}

        def visit(key, path, stack):
            require(key in offsets and key not in stack, "missing or recursive child")
            if key in parts:
                actual[parts[key]].add(path)
            used, counts, buffers = {key}, cells[key].copy(), adapters[key]
            for child, target in edges[key].items():
                desc, subtotal, added = visit(target, path+"/"+child if path else child, stack | {key})
                used.update(desc)
                counts.update(subtotal)
                buffers += added
            nodes[key] = used, counts, buffers
            return nodes[key]

        reached, totals, buffers = visit(TOP, "", set())
        expected = Counter({k.encode(): v for k, v in census["master_counts"].items()})
        expected[CELL] += buffers
        expected[RAM] = 944
        require(reached == offsets.keys() and totals == expected and buffers == 10335, "full import")
        require(actual == paths() and nodes[b"\\groq_linear32$groq_native_cluster.mac"][1][RAM] == 288,
                "matrix path inventory")
        for key, part in parts.items():
            top = "groq_native_"+part
            keep, counts, nbuf = nodes[key]
            nram = counts[RAM]
            require(nram == TYPES[part][1] and nbuf == (0 if part == "kernel" else 296), part)
            dest = out/("native_"+part)
            dest.mkdir()
            netlist = dest/(top+"_mapped.v")
            with netlist.open("xb") as g:
                for k, (begin, end) in offsets.items():
                    if k not in keep:
                        continue
                    block = data[begin:end]
                    if k == key:
                        old = b"module "+k+b" "
                        new = b"module "+top.encode()
                        renamed = block.replace(old, new, 1)
                        require(block != renamed and renamed.replace(new, old, 1) == block, "header")
                        block = renamed
                    g.write(block)
            require(mapped_sram_count(netlist, top) == nram, "extracted RAM count")
            info = dict(top=top, source_top=key.decode(), source_sha256=receipt["input_sha256"],
                        import_sha256=receipt["output_sha256"], paths=sorted(actual[part]),
                        definitions=len(keep), standard_cells=sum(counts.values())-nram,
                        feedthrough_buffers=nbuf, macros=nram, sha256=file_hash(netlist))
            (dest/"extraction.json").write_text(json.dumps(info, indent=2)+"\n")
            (dest/"copied.sha256").write_text(f"{info['sha256']}  {netlist.name}\n")
            print(part, len(actual[part]), nram, info["standard_cells"], info["sha256"])


if __name__ == "__main__":
    extract(*map(Path, sys.argv[1:]))
