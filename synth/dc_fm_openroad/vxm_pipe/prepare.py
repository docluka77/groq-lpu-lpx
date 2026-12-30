"""Create the II=4 two-stage-VXM programming profile in an isolated archive."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

REPO=Path(__file__).resolve().parents[3]


def prepare(root):
    if root==REPO or REPO in root.parents:
        raise ValueError("choose a new external build directory")
    root.mkdir()
    inputs=["rtl/*.sv","sram_ip/*.sv","compiler/*.py","arch_model/*.py","sw/*.py",
            "uvm_tb/vcs/*.py","docs/full_layer_measured.json","synth/dc_fm_openroad/*.py"]
    for suite in ("native_layer","linear_vliw"):
        for ext in ("sv","f","txt","args","tsv"):
            inputs.extend(str(p.relative_to(REPO)) for p in (REPO/"uvm_tb/vcs"/suite).glob("*."+ext))
    with subprocess.Popen(["git","archive","HEAD","--",*inputs],cwd=REPO,stdout=subprocess.PIPE) as proc:
        subprocess.run(["tar","xf","-","-C",str(root)],stdin=proc.stdout,check=True)
        if proc.wait():
            raise RuntimeError("incomplete archive")
    changed={}
    def patch(name,pairs):
        path=root/name
        text=path.read_text()
        old=hashlib.sha256(text.encode()).hexdigest()
        for a,b in pairs:
            if text.count(a)!=1:
                raise ValueError("profile drift in "+name+" at "+a)
            text=text.replace(a,b)
        path.write_text(text)
        changed[name]=dict(base=old,profile=hashlib.sha256(path.read_bytes()).hexdigest())

    patch("rtl/groq_dragonfly_8chip_cluster.sv",[
        ("  ,parameter bit P_MXM_INT8_ONLY = 0","  ,parameter bit P_VXM_PIPE_STAGE = 0\n  ,parameter bit P_MXM_INT8_ONLY = 0"),
        ("      .P_SNAPSHOT         (P_SNAPSHOT),",
         "      .P_VXM_PIPE_STAGE   (P_VXM_PIPE_STAGE),\n      .P_SNAPSHOT         (P_SNAPSHOT),")])
    stages=dict(AT_SEND=11,AT_RELEASE=15,AT_WRITE=23,AT_READ=24,AT_COMMIT=26,
                AT_REPLY=27,AT_REPLAY=12,READBACK=26)
    patch("rtl/groq_matvec_cluster.sv",
          [(f"localparam int {k}={n};",f"localparam int {k}=P_PROGRAM ? {n+1} : {n};") for k,n in stages.items()]+[
              ("groq_dragonfly_8chip_cluster #(.P_LOCAL_FILL", "groq_dragonfly_8chip_cluster #(.P_VXM_PIPE_STAGE(P_PROGRAM),.P_LOCAL_FILL")])
    patch("rtl/groq_linear32.sv",[
        ("logic [11:0] corrupt;","localparam int SEND_DELAY=P_PROGRAM ? 12 : 11;\n    logic [SEND_DELAY:0] corrupt;"),
        ("corrupt[11]","corrupt[SEND_DELAY]"),("corrupt[10:0]","corrupt[SEND_DELAY-1:0]")])
    patch("compiler/groq_linear_vliw.py",[
        (f"issue(t + {n},",f"issue(t + {n+1},") for n in (24,23,11)])
    patch("uvm_tb/vcs/linear_vliw/tb.sv",[
        ("rom[8*43]=0;","rom[8*44]=0;")])
    # Keep the independent checks against the old image and trace digests.
    # Undo only the three moves per transaction before comparing the kernel.
    patch("uvm_tb/vcs/native_layer/receipt.py",[
        ('    for name in ("parameters.hex", "linear.hex"):',
         '''    from hashlib import sha256
    linear = (root/"story"/"linear.hex").read_text().splitlines()
    if len(linear)!=2048 or any(len(w)!=36 or not 0<=int(w,16)<2**144 for w in linear):
        raise ValueError("bad kernel")
    for i in range(48):
        t = 32 + 4*i
        for slot,delta in ((0,11),(7,23),(7,24)):
            j = 8*(t+delta)+slot
            if int(linear[j],16)!=0 or int(linear[j+8],16)==0:
                raise ValueError("collision or missing delayed operation")
            linear[j],linear[j+8] = linear[j+8],linear[j]
    if sha256(("\\n".join(linear)+"\\n").encode()).hexdigest()!=base["image_sha256"]["linear.hex"]:
        raise AssertionError("kernel changed outside the 144 scheduled moves")
    for name in ("parameters.hex",):''')])
    (root/"profile.json").write_text(json.dumps(changed,indent=2)+"\n")


if __name__=="__main__":
    prepare(Path(sys.argv[1]).resolve())
