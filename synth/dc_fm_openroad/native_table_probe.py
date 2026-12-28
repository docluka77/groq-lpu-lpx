"""Drive every serialized native table with bit labels and all binary indices."""
from pathlib import Path
import re
import sys
import json


def require(value, message):
    if not value:
        raise ValueError(message)


def root(p):
    return p.read_text().split("\nmodule \\groq_native_cluster\n")[1].split("\nend\n")[0]


def cells(design, op):
    pairs = re.findall(r"^  cell \$"+op+r" (\S+)\n((?:    .+\n)+)  end$",design,re.M)
    result = dict(pairs)
    require(len(pairs)==len(result),"repeated cell")
    return result


def fields(body):
    return dict(row.split(maxsplit=2)[1:] for row in body.splitlines())


def probe(orig, new, manifest):
    a,b = root(orig),root(new)
    before,after = cells(a,"shiftx"),cells(b,"bmux")
    other = cells(b,"shiftx")
    cases = json.loads(manifest.read_text())["cases"]
    ids = {c[0] for c in cases}
    require(ids==before.keys()-other.keys()==after.keys()-cells(a,"bmux").keys(),"cell drift")
    require(all(v==before[n] for n,v in other.items()),"residual shiftx")
    total = 0
    width = 0
    muxes, references = [], []
    for i,(key,aw,yw,lo,k) in enumerate(cases):
        src, tgt = fields(before[key]),fields(after[key])
        require(tgt[r"\Y"]==src[r"\Y"],"changed destination")
        require([int(src[n]) for n in (r"\A_WIDTH",r"\Y_WIDTH",r"\B_WIDTH")]==[aw,yw,lo+k+1],"source widths")
        require([int(tgt[n]) for n in (r"\S_WIDTH",r"\WIDTH")]==[k,yw],"mux widths")
        require(src[r"\B"]=="{ 1'0 "+tgt[r"\S"].strip("{ }")+" "+str(lo)+"'"+"0"*lo+" }","index")
        name, *rest = src[r"\A"].split()
        offset = int(rest[0].split(":")[1][:-1]) if rest else 0
        width = max(width,offset+aw)
        selected=tgt[r"\A"].replace(name+" ",r"\din ")
        dest=f"[{total+yw-1}:{total}]"
        muxes.append(f"""  cell $bmux \\mux{i}
    parameter \\S_WIDTH {k}
    parameter \\WIDTH {yw}
    connect \\A {selected}
    connect \\S \\sel [{k-1}:0]
    connect \\Y \\dout {dest}
  end""")
        references.append(f"wire [{aw-1}:0] word{i} = din[{offset} +: {aw}];\n"
                          f"assign expect_y{dest}=word{i}[{{sel[{k-1}:0],{lo}'b0}} +: {yw}];")
        total += yw
    require(total>0 and 0<width<16384,"label width")
    Path("probe.il").write_text(f"""module \\tables
  wire width {width} input 1 \\din
  wire width 5 input 2 \\sel
  wire width {total} output 3 \\dout
"""+'\n'.join(muxes)+"\nend\n")
    Path("probe_tb.sv").write_text(f"""module probe_tb;
reg [{width-1}:0] din;
reg [4:0] sel;
wire [{total-1}:0] actual,expect_y;
tables dut(din,sel,actual);
integer p,q,j;
"""+"\n".join(references)+f"""
initial begin
  for(p=0;p<16;p=p+1) begin
    for(j=0;j<{width};j=j+1)
      din[j] = p==14 ? 1'b0 : p==15 ? 1'b1 : ((j+1)>>p)&1;
    for(q=0;q<32;q=q+1) begin
      sel=q;
      #1;
      if (actual!==expect_y) $fatal(1,"selector %0d bit plane %0d",q,p);
    end
  end
  $display("NATIVE_TABLES_PASS cells={len(cases)} width={total} patterns=16 controls=32");
  $finish;
end
endmodule
""")


if __name__=="__main__":
    probe(*map(Path,sys.argv[1:]))
