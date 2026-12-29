"""Bind routed memory subtrees into the prefetch map. No parent timing is inferred."""
from collections import Counter, defaultdict
from hashlib import sha256
import json
import mmap
from pathlib import Path
import re
import sys

from native_bank_grt import file_hash, require
from native_gate_storage import TOP, RAM, HEADER
from native_matrix_storage import TYPES, paths, INST
from native_prefetch_asap7 import expand, IMEM, ICU

DOC = Path(__file__).resolve().parents[2] / "docs"
CUT = {IMEM: "imem", br"\groq_native_kv$groq_native_cluster.cache": "kv",
       br"\groq_native_params$groq_native_cluster.params": "params"}
CUT.update({v[0].encode(): k for k, v in TYPES.items()})
PHYSICAL = {"imem": ("native_imem_branch", 8, 1), "params": ("native_cfg_paired", 80, 1),
            "kv": ("native_memory_repair", 64, 1), "lmem": ("native_memory_repair", 16, 16),
            "kernel": ("native_matrix_storage", 4, 8)}
BLOCK = re.compile(rb"^module .*?^endmodule\n", re.S | re.M)
ROUTED = re.compile(rb"^ (\w+) +(\S+) +\(", re.M)


def ports(block):
    pins = re.findall(br"^ +((?:input|output) (?:\[\d+:0\] )?\w+);$", block, re.M)
    order = block.partition(b"(")[2].partition(b");")[0]
    require(sorted(v.split()[-1] for v in pins) == sorted(x.strip() for x in order.split(b",")),
            "unparsed declarations in " + str(block[:70]))
    return sorted(pins)


def physical(part):
    return b"groq_native_" + (b"lmem" if part == "lmem7w" else part.encode())


def assemble(source, imem, params, kv, lmem, kernel, out):
    expected = json.loads((DOC / "native_prefetch_asap7.json").read_text())
    require(file_hash(source) == expected["netlist_sha256"], "wrong source cluster")
    out.mkdir()
    gates = out / "groq_native_cluster.v"
    routes = dict(imem=imem, params=params, kv=kv, lmem=lmem, kernel=kernel)
    graph, active, iface, receipt = {}, {}, {}, {}
    for part, path in routes.items():
        doc, direct, count = PHYSICAL[part]
        digest = file_hash(path)
        require(digest in (DOC / (doc+".json")).read_text(), "unrecognized route " + part)
        modules = set()
        for match in BLOCK.finditer(path.read_bytes()):
            body = match[0]
            name, = HEADER.findall(body)
            require(name not in active, "duplicate routed module")
            modules.add(name)
            active[name] = Counter(typ for typ, _ in ROUTED.findall(body))
            if name == physical(part):
                iface[part] = ports(body)
        require(modules == {physical(part)} | ({b"groq_native_slot"} if part == "imem" else set()),
                "unexpected route hierarchy " + part)
        leaf = b"groq_native_slot" if part == "imem" else RAM
        require(active[physical(part)][leaf] == direct, "missing routed children " + part)
        receipt[part] = dict(instances=count, source_sha256=digest, ports=len(iface[part]))
    require(active[b"groq_native_slot"][RAM] == 64, "wrong slot")
    iface["lmem7w"] = iface["lmem"]
    with source.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
        span, edges = {}, defaultdict(list)
        for m in BLOCK.finditer(data):
            body = m[0]
            key, = HEADER.findall(body)
            require(key not in graph, "duplicate definition")
            span[key] = m.span()
            graph[key] = Counter()
            for typ, child in INST.findall(body):
                graph[key][typ] += 1
                if typ != RAM and not typ.endswith(b"_ASAP7_75t_R"):
                    edges[key].append((typ, child.lstrip(b"\\").decode()))
            if key in CUT:
                require(ports(body) == iface[CUT[key]], "boundary mismatch "+CUT[key])
        total, _ = expand(graph)
        require(len(graph) == 192 and total == (15331442, 944), "source inventory")
        def read(k):
            a, b = span[k]
            return data[a:b]
        # Chip 7 west has a separate AGU definition. Check the complete body
        # and prove the wrapper identical under the two definition renames.
        x, y = [TYPES[k][0].encode() for k in ("lmem", "lmem7w")]
        extra, = graph[y].keys() - graph[x].keys()
        base, = [k for k in graph[x] if k.startswith(br"\groq_mem_agu$")]
        require(read(extra).replace(extra, base) == read(base) and
                read(y).replace(y, x).replace(extra, base) == read(x), "distinct west logic")
        intended = dict(paths(), imem={"imem"}, params={"params"}, kv={"cache"})
        seen = {k: set() for k in intended}
        keep = set()
        def walk(k, root):
            if k in CUT:
                seen[CUT[k]].add(root)
                return
            keep.add(k)
            for t, instance in edges[k]:
                walk(t, root + "/" + instance if root else instance)
        walk(TOP, "")
        require(seen == intended, "memory path mismatch")
        with gates.open("xb") as f:
            for key in span:
                if key not in keep:
                    continue
                body = read(key)
                active[key] = graph[key].copy()
                for child, n in graph[key].items():
                    if child not in CUT:
                        continue
                    part = CUT[child]
                    new = physical(part)
                    matches = re.findall(rb"^  "+re.escape(child)+rb" +\S+ +\((.*?)^  \);", body, re.M | re.S)
                    require(len(matches) == n, "unparsed boundary "+part)
                    for pins in matches:
                        names = re.findall(rb"^    \.(\w+)\(", pins, re.M)
                        require(sorted(names) == sorted(item.split()[-1] for item in iface[part]),
                                "incomplete named connection "+part)
                    old = b"\n  "+child+b" "
                    require(body.count(old) == n, "ambiguous replacement")
                    body = body.replace(old, b"\n  "+new+b" ")
                    del active[key][child]
                    active[key][new] += n
                f.write(body)
            for path in routes.values():
                f.write(path.read_bytes()+b"\n")
    (cells, macros), hierarchy = expand(active)
    require(macros == 944 and hierarchy[ICU.decode()]["instances"] == 8, "lost ICU or SRAM")
    for part, record in receipt.items():
        entry = hierarchy[physical(part).decode()]
        require(entry["instances"] == record["instances"], "wrong multiplicity")
        record.update(macros_per_instance=entry["macros"], cells_per_instance=entry["cells"])
    (out/"hierarchy.json").write_text(json.dumps(hierarchy, indent=2)+"\n")
    return dict(scope="routed memory gates in a mapped parent, no inter-block placement or timing",
                profile="lockstep prefetch, single-cycle KV", source_sha256=expected["netlist_sha256"],
                netlist_sha256=file_hash(gates), definitions=len(active), standard_cells=cells, macros=macros,
                routes=receipt, paths={k: sorted(v) for k,v in seen.items()})


if __name__ == "__main__":
    print(json.dumps(assemble(*map(Path, sys.argv[1:])), indent=2))
