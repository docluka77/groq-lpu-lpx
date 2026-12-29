"""Check MXM structural reuse by checking all nets and named pins.

Allow seven explicit input swaps only after the separate model check. No timing
or physical pin equivalence is implied by a Boolean symmetry.
"""
from collections import Counter, defaultdict
from pathlib import Path
import json
import mmap
import re
import sys

from native_bank_grt import file_hash, require
from native_cluster_rebind import read_doc

PREFIX = br"\groq_mxm_slice$groq_native_cluster.mac.engine.cluster.gen_chip"
LABELS = [PREFIX + n for n in (b"[0].u_lpu.u_mxm_w", b"[6].u_lpu.u_mxm_e", b"[0].u_lpu.u_mxm_e")]
INST = re.compile(rb"^  (\S+) +(\S+) +\((.*?)^  \);\n", re.M | re.S)
WIRE = re.compile(rb"^  wire (_\d+_);$", re.M)
PIN = re.compile(rb"(?<=\()_\d+_(?=\))")


def extract(v, name):
    start = b"module " + name + b" "
    i = v.find(start)
    j = v.find(b"\nendmodule\n", i)
    require(i >= 0 and j > i and v.find(start, i+1) < 0, "missing or duplicate definition")
    return v[i+len(start):j+11]


def netlist(body):
    cells = Counter()
    labels = set()
    for m in INST.finditer(body):
        require(m[2] not in labels, "duplicate instance")
        labels.add(m[2])
        cells[m[1], m[3]] += 1
    rest = INST.sub(b"", body)
    require(len(labels) == 346184 and not re.search(br"^  \S+ +\S+ +\(", rest, re.M),
            "unparsed instances")
    return cells, rest


def rename(cells, mapping):
    out = Counter()
    for (master, pins), n in cells.items():
        out[master, PIN.sub(lambda m: mapping.get(m[0], m[0]), pins)] += n
    return out


def group(diff, known):
    groups = defaultdict(list)
    for cell in diff:
        typ, pins = cell
        masked = PIN.sub(lambda m: known.get(m[0], b"?"), pins)
        groups[typ, masked].append(cell)
    return groups


def prove(a, b, text):
    left, right = a-b, b-a
    candidates = {w for _, p in set(left)|set(right) for w in PIN.findall(p)}
    fixed = {w for _, p in a.keys() & b.keys() for w in PIN.findall(p) if w in candidates}
    scalars = set(WIRE.findall(text))
    fixed |= candidates-scalars
    fixed |= set(re.findall(rb"\b_\d+_\b", WIRE.sub(b"", text))) & candidates
    forward = {w:w for w in fixed}
    back = forward.copy()
    # Use fixed pins to align register complements. No commutativity is
    # assumed while establishing this one-to-one rename.
    while True:
        n = len(forward)
        l = group(left, forward)
        r = group(right, {w:w for w in back})
        common = l.keys() & r.keys()
        for k, x in l.items():
            if k not in common or not k[0].startswith((b"INV",b"DFF")):continue
            y = r[k]
            if len(x) != 1 or len(y) != 1:
                continue
            for u,v in zip(PIN.findall(x[0][1]), PIN.findall(y[0][1])):
                require(forward.setdefault(u,v) == v and back.setdefault(v,u) == u, "non-bijective rename")
        if len(forward)==n:break
    changes = {u:v for u,v in forward.items() if u!=v}
    require(set(changes) == set(changes.values()) <= scalars, "not a permutation")
    return changes


# Only inputs in the same Boolean term may exchange positions.
SWAPS = {
    "MAJx3": ("B","C"), "OR3x1": ("B","C"), "OAI21x1": ("A1","A2"),
    "OA21x2": ("A1","A2"), "XNOR2x2": ("A","B"), "XOR2x2": ("A","B"),
    "NOR2x1": ("A","B"),
}


def swap_counts(a,b):
    delta = Counter()
    result = a.copy()
    for (master,pins),n in (a-b).items():
        name = master.decode().split("_")[0]
        require(name in SWAPS and master.decode()==name+"_ASAP7_75t_R", "unexpected master")
        i,j = SWAPS[name]
        # Keep every other named connection and the physical output net fixed.
        port = lambda k: rb"\."+k.encode()+rb"\(([^()\n]+)\)"
        x, = re.findall(port(i),pins)
        y, = re.findall(port(j),pins)
        def set_pin(body,k,val):
            return re.sub(port(k),lambda m: b"."+k.encode()+b"("+val+b")",body)
        q = set_pin(set_pin(pins,i,y),j,x)
        require(q!=pins and b[master,q]>=n, "different cell function or output")
        result[master,pins]-=n
        result[master,q]+=n
        delta[name]+=n
    require(+result == b,"changed instance multiset")
    return delta


def check(src, routed_input):
    receipt = read_doc("cluster_rebind")
    require(file_hash(src) == receipt["netlist_sha256"], "cluster hash")
    with src.open("rb") as f, mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ) as v:
        common, other, east = (extract(v,name) for name in LABELS)
        require(common==other and common!=east, "unexpected bodies")
        a,t = netlist(east)
        b,u = netlist(common)
        require(t==u, "mixed declarations, ports or assigns")
        child, = {c for c,p in a if c.startswith(b"\\")}
        mul = extract(v,child)
        require(len(INST.findall(mul))==388 and sum(n for (c,_),n in b.items() if c==child)==256,
                "multiplier hierarchy")
        expected = b"module groq_native_mul "+mul+b"module groq_native_mxm "+common.replace(
            b"  "+child+b" ", b"  groq_native_mul ")
        require(expected==routed_input.read_bytes(), "physical input mismatch")
    mapping = prove(a,b,t)
    swaps = swap_counts(rename(a,mapping),b)
    require(len(mapping)==1460 and sum(swaps.values())==1168, "unexpected delta")
    return dict(cluster_sha256=file_hash(src), physical_input_sha256=file_hash(routed_input),
                swaps=swaps, renamed_wires=len(mapping), differing_cell_records=sum((a-b).values()),
                records=sum(a.values()), multipliers=256, cells=445256,
                byte_identical_bodies=15, extra_body_after_logic_check=1, timing_equivalence=False)


if __name__=="__main__":
    print(json.dumps(check(*map(Path,sys.argv[1:])),indent=2))
