"""Factor constant pins and readback wires at a native eight-LPU boundary.

Emit a separate DC elaboration source, never alter the reference RTL.
The link contains only wires, tied pins, and a single full LPU instance.
"""
from pathlib import Path
import re
import sys


def check(ok, text):
    if not ok:
        raise ValueError(text)


def generate(src, dest):
    lpu = (src/"rtl/groq_lpu_top.sv").read_text()
    fabric = (src/"rtl/groq_dragonfly_8chip_cluster.sv").read_text()
    name = "groq_lpu_top"
    link = "groq_native_lpu_link"
    h = lpu[lpu.index("module "+name):].split("\n);", 1)[0] + "\n);\n"
    check(fabric.count(name + " #(") == 1, "LPU specialization changed")
    a, b = fabric.index("    "+name+" #("), fabric.index("    ) u_lpu (")
    param = fabric[a:b].strip()+"\n    )"
    param = param.replace("P_MXM_ENABLE_FP8   (!P_MXM_INT8_ONLY)", "P_MXM_ENABLE_FP8   (P_MXM_ENABLE_FP8)")
    param = param.replace("P_MXM_ENABLE_FP16  (!P_MXM_INT8_ONLY)", "P_MXM_ENABLE_FP16  (P_MXM_ENABLE_FP16)")
    check("P_MXM_INT8_ONLY" not in param, "unknown precision")
    # The native specialization has P_WEST_EJECT=0. Keep all three
    # reads at their original indices. Do not discard the observed lanes.
    users = re.findall(r"^    assign (cluster_(?:sink_valid|readback_valid|readback_data)_o)\[c\]\s*= P_WEST_EJECT \? .*? : (.*);$", fabric, re.M)
    check(users == [('cluster_sink_valid_o','eval_unused[groq_pkg::SLICE_MEM_E][0]'),
                    ('cluster_readback_valid_o','wval_unused[groq_pkg::SLICE_MXM_E][15]'),
                    ('cluster_readback_data_o','wdat_unused[groq_pkg::SLICE_MXM_E][15]')], "tap drift")
    body = fabric[b:].split("    );",1)[0]
    bindings = re.findall(r'\.(ext_(?:east|west)_inject_(?:en|data)_i|stream_(?:data|valid)_(?:east|west)_o)\s*\((\S+?)\),',body)
    pins = dict(bindings)
    check(len(pins)==len(bindings)==8, "pin count")
    header = h.replace("module "+name,"module "+link)
    internal = []
    for pin, wire in bindings:
        line, = re.findall(r"^  (?:input|output) +logic .*? +"+pin+r",$",h,re.M)
        header = header.replace(line+"\n","")
        fabric,n = re.subn(r"^      \."+pin+r"\s*\(.*\),\n", "", fabric, flags=re.M)
        check(n==1, pin)
        if pin.startswith("ext_"):
            check(wire=="'0" or ("assign "+wire+" = '0;") in fabric, wire)
            pins[pin]="'0"
        else:
            internal.append(line.replace("output logic","wire").replace(pin+",",wire+";"))
    newports = ["    output wire " + ("[P_STREAM_WIDTH-1:0] " if "data" in port else "")+port for port,_ in users]
    header = header.replace("\n);",",\n"+",\n".join(newports)+"\n);")
    # Use explicit named pins even for pass-through ports.
    portnames = []
    for line in h.splitlines():
        if not re.match(r"^  (input|output)\s+logic ",line):
            continue
        portnames.append(line.split(chr(96))[0].strip().rstrip(",").split()[-1])
    check(sorted(portnames) == sorted(re.findall(r"\.(\w+)\s*\(",body)), "port or binding drift")
    mapping = ",\n".join("      ."+p+"("+pins.get(p,p)+")" for p in portnames)
    taps = ["    assign "+p+" = "+expr+";" for p,expr in users]
    adapter = header+"\n".join(internal+taps)+"\n"+param+" u_core (\n"+mapping+"\n    );\nendmodule\n"
    fabric = fabric.replace(name + " #(", link + " #(")
    attach = "\n".join("      ."+p+"("+p+"[c])," for p,_ in users)
    fabric = fabric.replace("    ) u_lpu (\n","    ) u_lpu (\n"+attach+"\n")
    for p,expr in users:
        fabric,n=re.subn(r"^    assign "+p+r"\[c\].*\n", "", fabric, flags=re.M)
        check(n==1, p)
    for wire in ["eval_unused","edat_unused","wval_unused","wdat_unused"]:
        check(fabric.count(wire)==1, "observed additional tap on "+wire)
    (dest/"lpu_port.sv").write_text(h+"endmodule\n")
    (dest/"adapter.sv").write_text(adapter)
    (dest/"interconnect.sv").write_text(fabric)


if __name__ == "__main__":
    generate(Path(sys.argv[1]), Path(sys.argv[2]))
