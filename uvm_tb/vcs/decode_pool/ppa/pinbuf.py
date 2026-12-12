"""Add explicit non-inverting SG13 pin buffers to the mapped store."""
import re,sys
from pathlib import Path
src,dst,depth=sys.argv[1:]
s=Path(src).read_text()
lines=[]
def stage(name,wide,signal):
    lines.append(f"  wire [{wide-1}:0] {name}_src;")
    lines.append(f"  assign {name}_src = {signal} ;")
    prev=name+"_src"
    for layer,cell in enumerate(["dlygate4sd3_1"]*int(depth)+["buf_16" if name=="din_feed" else "buf_8"]):
        tag=f"{name}_{layer}"
        lines.append(f"  wire [{wide-1}:0] {tag};")
        for j in range(wide):
            lines.append(f"  sg13g2_{cell} {tag}_u{j} (.A({prev}[{j}]),.X({tag}[{j}]));")
        prev=tag
    return prev
din=stage("din_feed",128,"data_i")
n={}
def repl(m):
    port,signal=m.groups()
    if port=="DIN":
        return m[0].replace("data_i",din)
    key=(port,signal)
    if key not in n:
        n[key]=stage(f"feed_{len(n)}",11 if port=="ADDR" else 1,signal)
    return f".A_{port}({n[key]})"
s,count=re.subn(r'\.A_(ADDR|DIN|WEN|REN|MEN)\(([^)]+)\)',repl,s)
assert count==90
# Identical buffered clock branches, each serves two 64-bit macros.
lines.extend(["  wire ckroot;", "  sg13g2_buf_16 root_cell (.A(clk),.X(ckroot));"])
for pair in range(9):
    lines.extend([f"  wire ck{pair};",f"  sg13g2_buf_4 ckbuf{pair} (.A(ckroot),.X(ck{pair}));"])
    s=s.replace(".A_CLK(clk)",f".A_CLK(ck{pair})",2)
pos=s.index("  RM_IHPSG13_")
s=s[:pos]+"\n".join(lines)+"\n"+s[pos:]
Path(dst).write_text(s)
print("delay stages",depth,"bundles",len(n),"cells",sum(x.startswith("  sg13") for x in lines))
