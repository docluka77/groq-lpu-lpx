"""Lower fixed-stride native shiftx reads to a table of exact bit slices.

Run on Yosys RTLIL after memory_map. Never touch a variable or negative
stride, a sign-extended source, or an expression we cannot decode.
"""
from pathlib import Path
from collections import Counter
import hashlib
import json
import re
import sys

SHIFT = re.compile(r"^  cell \$shiftx (\S+)\n((?:    [^\n]*\n)+)  end\n", re.M)
ADDRESS = re.compile(r"\{ 1'0 (.+) (\d+)'(0+) \}")
SOURCE = re.compile(r"(\\\w+)(?: \[(\d+):(\d+)\])?")
SLICE = re.compile(r"(\\\w+) \[(\d+):(\d+)\]|(\d+)'(x+)")


def check(test, why):
    if not test:
        raise ValueError(why)


def decode(body):
    fields = dict(re.findall(r"^    (?:parameter|connect) \\(\w+) (.*)$",body,re.M))
    if fields.keys() != {"A_SIGNED","A_WIDTH","B_SIGNED","B_WIDTH","Y_WIDTH","A","B","Y"}:
        return None
    if fields["A_SIGNED"]!="0" or fields["B_SIGNED"]!="1":
        return None
    b = ADDRESS.fullmatch(fields["B"])
    a = SOURCE.fullmatch(fields["A"])
    if not (a and b):
        return None
    low = int(b[2])
    aw,bw,yw = (int(fields[key+"_WIDTH"]) for key in "ABY")
    k = bw - 1 - low
    if not (1 <= k <= 5 and 7 <= low <= 10 and 1 <= yw <= 1<<low):
        return None
    check(len(b[3])==low, "unexpected zero padding")
    off = int(a[3] or "0")
    check(a[2] is None or int(a[2])+1-off==aw, "source width")
    # A concatenation such as part + chip[1:0] must retain both fields.
    selector = b[1]
    if not re.fullmatch(r"(?:\\|\$)\w+(?: \[\d+(?::\d+)?\])?",selector):
        selector = "{ "+selector+" }"
    return a[1],off,aw,yw,selector,low,k,fields["Y"]


def slices(args):
    name,offset,aw,yw,sel,low,k,y = args
    terms = []
    for q in reversed(range(1<<k)):
        start = q << low
        valid = max(0, min(yw,aw-start))
        if valid < yw:
            terms.append(str(yw-valid)+"'"+"x"*(yw-valid))
        if valid:
            terms.append(f"{name} [{offset+start+valid-1}:{offset+start}]")
    return "{ "+" ".join(terms)+" }"


def verify(table, args):
    """Decode the actual mux table in LSB-first order and check all addresses."""
    name,off,aw,width,sel,low,k,y = args
    bits = []
    check(table.startswith("{ ") and table.endswith(" }"),"table")
    rest = table[2:-2]
    while rest:
        item = SLICE.match(rest)
        check(item, "unknown data token")
        if item[1]:
            bits.extend((item[1],i) for i in range(int(item[2]), int(item[3])-1,-1))
        else:
            check(len(item[5])==int(item[4]),"X width")
            bits.extend([None]*int(item[4]))
        rest = rest[item.end():].lstrip()
    bits.reverse()
    check(len(bits)==width*(1<<k), "table size")
    for i,actual in enumerate(bits):
        q, lane = divmod(i,width)
        address = int("0"+format(q,"0%db"%k)+"0"*low,2)+lane
        expected = (name,off+address) if address<aw else None
        check(expected==actual, (i,expected,actual))
    return len(bits), bits.count(None)


def convert(src, dst):
    data = src.read_text()
    scope = "\nmodule \\groq_native_cluster\n"
    check(data.count(scope)==1,"top")
    head,top=data.split(scope)
    top,tail=top.split("\nend\n",1)
    result=Counter()
    cases=[]
    def sub(m):
        args=decode(m[2])
        if args is None:
            result["unchanged_top_shiftx"]+=1
            return m[0]
        name,off,aw,width,sel,low,k,y=args
        table=slices(args)
        count,undefined=verify(table,args)
        result.update(dict(replaced=1,addresses=1<<k,output_bits=count,x_padding_bits=undefined))
        cases.append([m[1],aw,width,low,k])
        return (f"  cell $bmux {m[1]}\n    parameter \\S_WIDTH {k}\n"
                f"    parameter \\WIDTH {width}\n    connect \\A {table}\n"
                f"    connect \\S {sel}\n    connect \\Y {y}\n  end\n")
    out=SHIFT.sub(sub,top)
    check(result["replaced"]>0,"nothing lowered")
    with dst.open("x") as f:
        f.write(head+scope+out+"\nend\n"+tail)
    return dict(counts=result,cases=cases,sha256={f.name: hashlib.sha256(f.read_bytes()).hexdigest()
                                               for f in [src,dst]})


if __name__=="__main__":
    print(json.dumps(convert(Path(sys.argv[1]),Path(sys.argv[2])),indent=2))
