"""Check the DC port adapter against the native 8 x 16 x 128 stream geometry."""
from pathlib import Path
import re
import sys


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def inspect(file, core):
    text = Path(file).read_text()
    header, body = text.split(";", 1)
    check(header.count("module groq_native_lpu_link (")==1, "link definition")
    inst = re.split(r"^\s*"+re.escape(core)+r"\s+u_core\s*\(", body, flags=re.M)
    check(len(inst)==2, "unique u_core")
    decls, tail = inst
    for decl in decls.split(";"):
        if decl.strip():
            check(re.match(r"^\s*(wire|input|output)\s+",decl), "logic outside LPU")
    pairs = re.findall(r"\.(\w+)\s*\(([^()]*)\)",tail)
    rest = re.sub(r"\.(\w+)\s*\(([^()]*)\)", "", tail)
    check(re.fullmatch(r"[,\s]*\)\s*;\s*endmodule\s*",rest), "extra logic")
    actual = {k:re.sub(r"[{}\s]", "", v).split(",") for k,v in pairs}
    check(len(actual)==len(pairs)==72, "port cardinality")
    rtl = (Path(__file__).resolve().parents[2]/"rtl/groq_lpu_top.sv").read_text()
    signature = rtl.split("module groq_lpu_top #(",1)[1].split("\n);",1)[0]
    ports = {s.split(chr(96))[0].strip().rstrip(",").split()[-1]
             for s in signature.splitlines() if re.match(r"^  (input|output)\s+logic ",s)}
    widths = {"imem_vliw_bundle_i":144, "pc_slice_o":16,
              "slice_vliw_bundle_o":144, "pc_row_o":8}
    expected = {k:[k] for k in ports}
    for k,width in widths.items():
        expected[k]=[f"\\{k}[{i}][{j}]" for i in reversed(range(8)) for j in reversed(range(width))]
    # DC uses explicit non-ANSI port expressions for packed arrays.
    # Audit both ends. A swap in either one permutes the bus.
    external = header.split("module groq_native_lpu_link (",1)[1].rstrip()
    check(external.endswith(")"), "malformed port header")
    aliases = re.findall(r"\.(\w+)\s*\(([^()]*)\)",external)
    check(len(aliases)==len(widths) and {k for k,_ in aliases}==widths.keys(), "packed ports")
    for k,v in aliases:
        check(re.sub(r"[{}\s]", "", v).split(",")==expected[k], "header order "+k)
    outer = re.sub(r"\.(\w+)\s*\([^()]*\)",r"\1",external[:-1])
    names = [field.strip() for field in outer.split(",")]
    exposed = {p for p in ports if not p.startswith(("ext_east_", "ext_west_", "stream_"))}
    taps = {"cluster_sink_valid_o","cluster_readback_valid_o","cluster_readback_data_o"}
    check(len(names)==len(set(names)) and set(names)==exposed | taps, "external ports")
    portmap = {}
    widths_seen = {"input":0, "output":0}
    for decl in decls.split(";"):
        match = re.fullmatch(r"\s*(input|output)\s+(?:\[(\d+):0\]\s+)?(.*)",decl.strip(),re.S)
        if not match:
            continue
        direction, msb, signals = match.groups()
        for signal in signals.split(","):
            name=signal.strip()
            width=int(msb or 0)+1
            check(name not in portmap, "duplicate declaration "+name)
            portmap[name] = (direction,width)
            widths_seen[direction]+=width
    check(widths_seen=={"input":1810, "output":1827}, "port widths")
    for k in exposed | taps:
        direction = "output" if k in taps else next(
            s.strip().split()[0] for s in signature.splitlines()
            if re.match(r"^  (input|output)\s+logic ",s)
            and s.split(chr(96))[0].strip().rstrip(",").split()[-1]==k)
        for bit in expected.get(k,[k]):
            check(portmap[bit][0]==direction and (k not in widths or portmap[bit][1]==1), "port "+bit)
    for side in ["east","west"]:
        expected[f"ext_{side}_inject_en_i"]=["1'b0"]*128
        expected[f"ext_{side}_inject_data_i"]=["1'b0"]*16384
        valid,data=[],[]
        for i in reversed(range(8)):
            for j in reversed(range(16)):
                stem=side[0]
                if side=="east" and (i,j)==(7,0):
                    valid.append("cluster_sink_valid_o")
                elif side=="west" and (i,j)==(6,15):
                    valid.append("cluster_readback_valid_o")
                    data.append("cluster_readback_data_o")
                    continue
                else:
                    valid.append(f"\\{stem}val_unused[{i}][{j}]")
                data.extend(f"\\{stem}dat_unused[{i}][{j}][{b}]" for b in reversed(range(128)))
        expected[f"stream_valid_{side}_o"]=valid
        expected[f"stream_data_{side}_o"]=data
    check(actual.keys()==expected.keys(), "unexpected passthrough names")
    for k,v in expected.items():
        check(v==actual[k], "bad pin order: "+k)
    check(re.search(r"^  output \[127:0\] cluster_readback_data_o;",decls,re.M), "readback bus width")
    return dict(ports=len(pairs), injection_zero_bits=33024, observed_bits=130,
                sink_east=[7,0], readback_west=[6,15])


if __name__=="__main__":
    print(inspect(sys.argv[1],Path("plan.txt").read_text().splitlines()[17]))
