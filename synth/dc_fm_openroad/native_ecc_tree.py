"""Rebalance mapped SECDED parity trees, checking every boundary and inversion."""
from collections import Counter
from pathlib import Path
from hashlib import sha256
import json
import re
import sys

ECC = re.compile(r"^module \\groq_sram_ecc_secded\$\S+ .*?^endmodule", re.M | re.S)
CELL = re.compile(r"^  (\w+)_ASAP7_75t_R (\w+) \(\n(.*?)^  \);\n", re.M | re.S)
WIRE = re.compile(r"(?:_\d+_|ecc_fold_\d+)")


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def parse(t):
    nodes = {}
    boundary = []
    for kind, name, body in CELL.findall(t):
        pins = dict(re.findall(r"\.(\w+)\(([^)]+)\)", body))
        y = pins.pop("Y")
        if kind in ("XOR2x2", "XNOR2x2"):
            check(set(pins)=={"A", "B"} and y not in nodes, name)
            nodes[y] = (pins["A"],pins["B"],kind=="XNOR2x2",name)
        else:
            boundary.extend(pins.values())
    check(len(nodes)>400 and "  assign " not in t and
          "_ASAP7_" not in CELL.sub("",t), "unknown ECC structure")
    roots = sorted({n for n in nodes if n in boundary or not WIRE.fullmatch(n)})
    return nodes, roots


def cones(nodes, roots):
    memo = {}
    def cone(n):
        if n not in nodes:
            return Counter({n:1}),False,0
        if n not in memo:
            a,b,inv,_ = nodes[n]
            x,p,d=cone(a)
            y,q,e=cone(b)
            memo[n]=(x+y,p^q^inv,1+max(d,e))
        return memo[n]
    return {r:cone(r) for r in roots}


def flatten(t):
    return CELL.sub(lambda m: "" if m[1] in ("XOR2x2","XNOR2x2") else m[0],t)


def rewrite(t):
    old, roots = parse(t)
    before = cones(old,roots)
    # Retain all non-XOR drivers and end nets. Reuse internal net names
    # for the balanced tree, allocating additional wires only when a
    # shared subexpression is unfolded. Pair adjacent bit positions.
    spare = sorted(set(old)-set(roots))
    extra = []
    cells = []
    def emit(values, out, inv):
        if len(values) == 1:
            return values[0]
        i = len(values)//2
        a = emit(values[:i],None,False)
        b = emit(values[i:],None,False)
        if out is None:
            if spare:
                out=spare.pop()
            else:
                out=f"ecc_fold_{len(extra)}"
                extra.append("  wire "+out+";\n")
        kind = "XNOR" if inv else "XOR"
        cells.append(f"  {kind}2x2_ASAP7_75t_R fold_{len(cells)} (\n"
                     f"    .A({a}),\n    .B({b}),\n    .Y({out})\n  );\n")
        return out
    check("fold_" not in t,"identifier collision")
    for sink,(terms,invert,depth) in before.items():
        names=sorted(terms.elements(),key=lambda n:re.sub(r"\d+",lambda m:m[0].zfill(8),n))
        emit(names,sink,invert)
    original = flatten(t)
    new = original.replace("endmodule","".join(extra+cells)+"endmodule")
    mapped, endpoints = parse(new)
    after = cones(mapped,endpoints)
    check(flatten(new)==original.replace("endmodule","".join(extra)+"endmodule"), "logic drift")
    check(roots==endpoints and all(before[r][:2]==after[r][:2] for r in roots),"parity mismatch")
    return new, dict(boundaries=len(roots),old_cells=len(old),new_cells=len(mapped),
                     old_max_xor_depth=max(v[2] for v in before.values()),
                     new_max_xor_depth=max(v[2] for v in after.values()))


if __name__ == "__main__":
    src,dst=map(Path,sys.argv[1:])
    text=src.read_text()
    m,=ECC.finditer(text)
    gate,stats=rewrite(m[0])
    with dst.open("x") as f:
        f.write(text[:m.start()]+gate+text[m.end():])
    stats.update(source=sha256(src.read_bytes()).hexdigest(),result=sha256(dst.read_bytes()).hexdigest())
    print(json.dumps(stats,indent=2))
