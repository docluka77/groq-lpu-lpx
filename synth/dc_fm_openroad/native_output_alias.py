"""Check and materialize output-to-output connections in mapped ASAP7 Verilog."""
from collections import Counter
import re
from native_bank_receipt import require

PREFIX = b"native_out_"
BUF = re.compile(rb"^  BUFx2_ASAP7_75t_R native_out_(\d+) \(\n"
                 rb"    \.A\((\w+(?:\[\d+\])?)\),\n    \.Y\((\w+(?:\[\d+\])?)\)\n  \);\n", re.M)
SELECT = re.compile(rb"(\w+)(?:\[(\d+)(?::(\d+))?\])?")
FAMILIES = {b"groq_native_div_const": ("div", 32), b"groq_mxm_slice": ("mxm", 16),
            b"groq_head_reduce": ("head", 1), b"groq_c2c_serdes_pcs": ("pcs", 8),
            b"groq_pcie_c2c_dma": ("dma", 1), b"groq_sram_ecc_secded": ("ecc", 72)}


def bus(name, i):
    return f"{name}[{i}]".encode()


def wanted(family):
    if family == "div":
        return {bus("Y", i): b"Y[63]" for i in range(34, 63)}
    if family == "head":
        return {**{bus("ready_o", i): b"ready_o[7]" for i in range(7)},
                **{bus("logits_o", 32*c+i): bus("logits_o", 32*c+31)
                   for c in range(32) for i in range(25, 31)}}
    if family == "mxm":
        return {bus("stream_out_data_o", i): bus("accum_vec_o", 32*(i//8)+i%8) for i in range(128)}
    if family == "ecc":
        return {b"syndrome[7]": b"single_err_detected",
                **{bus("ecc_out", i): bus("codeword_out", 64+i) for i in range(8)}}
    if family == "dma":
        return {bus(dst, i): bus(src, i) for src, n, targets in
                [("host_mem_e_bank_o", 2, ["imem_wr_slice_o", "host_mem_w_bank_o"]),
                 ("host_mem_e_addr_o", 10, ["imem_wr_addr_o", "host_mem_w_addr_o"])]
                for dst in targets for i in range(n)}
    require(family == "pcs", "unknown family")
    return {bus(dst, i): bus("phy_tx_frame_o", start+i)
            for dst, start, width in [("tx_sync_hdr_o", 160, 2), ("tx_scrambled_payload_o", 0, 128),
                                      ("tx_meta_o", 128, 16), ("tx_crc16_o", 144, 16)]
            for i in range(width)}


def outputs(expr, ports):
    if expr.startswith(b"{") and expr.endswith(b"}"):
        return [bit for item in expr[1:-1].split(b",") for bit in outputs(item.strip(), ports)]
    match = SELECT.fullmatch(expr)
    require(match and match[1] in ports, "unsupported alias "+repr(expr[:60]))
    name, hi, lo = match.groups()
    mode, n = ports[name]
    require(mode == b"output", "wrong direction")
    if n == 1:
        require(hi is None, "scalar slice")
        return [name]
    h, l = (int(hi), int(lo or hi)) if hi else (n-1, 0)
    require(0 <= l <= h < n, "alias bounds")
    return [name+b"[%d]" % i for i in range(h, l-1, -1)]


def validate(data, family):
    spec = wanted(family)
    matches = BUF.findall(data)
    require([int(i) for i, _, _ in matches] == list(range(len(spec))) and
            data.count(PREFIX) == len(spec) and {y: a for _, a, y in matches} == spec, "output pin map")
    return matches


def materialize(name, data, port, assign):
    kind = name.lstrip(b"\\").split(b"$")[0]
    ports = {p: (d, int(w or 0)+1) for d, w, p in port.findall(data)}
    out = {p for p, (d, _) in ports.items() if d == b"output"}
    edits = []
    count = 0
    for m in assign.finditer(data):
        target, source = m.groups()
        if not all(set(re.findall(rb"\w+", expr)) & out for expr in (target, source)):
            continue
        ys, aa = outputs(target, ports), outputs(source, ports)
        require(len(ys) == len(aa), "output width")
        new = b"".join(b"  BUFx2_ASAP7_75t_R native_out_%d (\n    .A(%s),\n    .Y(%s)\n  );\n" %
                       (count+i, a, y) for i, (a, y) in enumerate(zip(aa, ys)))
        edits.append((m[0], new))
        count += len(ys)
    require(bool(edits) == (kind in FAMILIES), "unexpected output alias "+repr(name))
    if not edits:
        return data, None
    family = FAMILIES[kind][0]
    original = data
    for old, new in edits:
        require(data.count(old) == 1, "ambiguous assignment")
        data = data.replace(old, new)
    validate(data, family)
    restored = data
    for old, new in edits:
        restored = restored.replace(new, old)
    require(restored == original, "modified external logic")
    return data, (family, len(edits), count)


def census(groups, used):
    actual = Counter()
    for name, (family, _, _) in groups.items():
        actual[family] += used[name]
    require(actual == Counter(dict(FAMILIES.values())) and len(groups) == 9 and
            sum(x[1] for x in groups.values()) == 20, "alias hierarchy")
    counts = {family: n*len(wanted(family)) for family, n in sorted(actual.items())}
    require(sum(counts.values()) == 5143, "output buffer count")
    return counts


def export_probes(dest, groups, graph, header):
    """Write self-contained subtrees for independent OpenDB checks."""
    import mmap
    with dest.open("rb") as src, mmap.mmap(src.fileno(), 0, access=mmap.ACCESS_READ) as data:
        spans = {}
        for match in re.finditer(rb"^module .*?^endmodule\n", data, re.S | re.M):
            key, = header.findall(data, match.start(), match.end())
            spans[key] = match.span()
        require(spans.keys() == graph.keys(), "probe definitions")
        counts = Counter()
        for key, (family, _, _) in sorted(groups.items()):
            name = f"alias_{family}{counts[family]}"
            counts[family] += 1
            tag = name.encode()
            path = dest.parent/name
            begin, end = spans[key]
            block = data[begin:end]
            original = b"module "+key
            replaced = b"module "+tag
            probe = block.replace(original, replaced, 1)
            require(probe != block and probe.replace(replaced, original, 1) == block, "probe header")
            pins = validate(probe, family)
            with path.with_suffix(".pins").open("xb") as f:
                for i, a, y in pins:
                    f.write(PREFIX+i+b" "+a+b" "+y+b"\n")
            seen = set()

            def write(node, f):
                if node in seen:
                    return
                seen.add(node)
                for child in graph[node]:
                    if child in graph:
                        write(child, f)
                a, b = spans[node]
                f.write(probe if node == key else data[a:b])
            with path.with_suffix(".v").open("xb") as f:
                write(key, f)
    require(counts == {"div": 1, "ecc": 1, "mxm": 3, "pcs": 2, "dma": 1, "head": 1},
            "probe types")
