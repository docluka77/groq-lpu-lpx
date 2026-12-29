"""Derive standalone and integrated issue-bit visibility without reading a passing report."""
from collections import Counter, defaultdict
from pathlib import Path
import re
import sys

from native_bank_receipt import require, digest


def unused(path):
    require(digest(path)=="f330785607a1c741be123b36912211c1de6322f19a0a328cac5a9ac4f7655098","different DC parent")
    src=path.read_text()
    _,parent=src.split("  groq_native_imem imem (")
    mapping=parent.split(");",1)[0].split(".slots_o(")[1].split(")",1)[0].strip()
    require(mapping.startswith("{") and mapping.endswith("}"),"slot connection")
    pins=[t.strip() for t in mapping[1:-1].split(",")][::-1]
    require(pins.count("trace_o")==1 and pins.index("trace_o")==720 and
            re.search(r"output\s+\[15:0\]\s+trace_o\s*;",src),"trace connection")
    pins[720:721]=[f"trace_o[{b}]" for b in range(16)]
    require(len(pins)==len(set(pins))==1152,"nonunique output wire")
    cluster=src.split("module groq_native_cluster (")[1].split("endmodule")[0]
    # A DC open wire occurs only in its declaration and the slot connection.
    refs=Counter(re.findall(r"SYNOPSYS_UNCONNECTED__\d+\b",cluster))
    declarations=set()
    for group in re.findall(r"^  wire\s+([^;]+);",cluster,re.M):
        declarations.update(re.findall(r"SYNOPSYS_UNCONNECTED__\d+\b",group))
    external=set()
    for i,wire in enumerate(pins):
        if not re.fullmatch(r"SYNOPSYS_UNCONNECTED__\d+",wire):
            require(wire in (f"\\slots[{i//144}][{i%144}]",f"trace_o[{i-720}]")
                    or re.fullmatch(r"N\d+",wire),"unexpected wire "+wire)
            external.add(i)
        else:
            require(wire in declarations and refs[wire]==2,'parent fanout '+wire)
    # op + tick comparisons across all slots. MEM_E contributes drain op and address.
    internal={144*k+b for k in range(8) for b in (*range(136,140),*range(72,88))}
    internal.update(144*7+b for b in (*range(132,136),*range(56,72)))
    invisible=set(range(1152))-internal-external
    require((len(external),len(internal),len(invisible))==(140,180,852),"changed visibility")
    mod=src.split("module groq_native_imem (")[1].split("endmodule")[0]
    cells={}
    nets=defaultdict(list)
    for kind,name,body in re.findall(r"^  (\w+) (\w+) \( (.*?)\);",mod,re.M|re.S):
        terms=dict(re.findall(r"\.(\w+)\(\s*([\w\[\]]+)\s*\)",body))
        require(name not in cells,"duplicate instance "+name)
        cells[name]=(kind,terms)
        for pin,net in terms.items():
            nets[net].append((kind,name,pin))
    require(sum(name.startswith("issue_q_reg_") for name in cells)==1152,"issue bank")
    dead=set()
    for i in sorted(invisible):
        name=f"issue_q_reg_{i//144}__{i%144}_"
        kind,pins_d=cells[name]
        require(kind=="FD1" and set(pins_d)=={"D","CP","QN"} and pins_d["CP"]=="clk",name)
        q,d=pins_d["QN"],pins_d["D"]
        out=f"slots_o[{i}]"
        require(len(nets[q])==3 and len(nets[d])==2 and len(nets[out])==1,"loads "+name)
        require(Counter((k,p) for k,n,p in nets[q])==Counter([("FD1","QN"),("NR2I","A"),("EON1P","A")]),str(nets[q]))
        for k,n,p in nets[q]:
            terms=cells[n][1]
            if k=="NR2I":
                require(terms["Z"]==out,"wrong port "+name)
            if k=="EON1P":
                require(terms["Z"]==d and terms["C"]==f"fetch[{i}]","cross-bit feedback "+name)
        dead.add(f"groq_native_cluster/imem/issue_q_reg[{i//144}][{i%144}]")
    return dead


if __name__=="__main__":
    print("UNOBSERVED_ISSUE_BITS",len(unused(Path(sys.argv[1]))))
