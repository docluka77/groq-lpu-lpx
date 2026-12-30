"""Audit both sides of the linear32 schedule contract against frozen measurements."""
from hashlib import sha256
from pathlib import Path
import json
import re
import subprocess
import sys

REPO=Path(__file__).resolve().parents[3]


def require(ok,message):
    if not ok:
        raise ValueError(message)


def digest(f):
    return sha256(f.read_bytes()).hexdigest()


def audit(src,linear,run,cross,model):
    # Load the independent oracle and the image/trace receipt from the generated tree.
    sys.path.insert(0,str(src/"synth/dc_fm_openroad"))
    from native_replay_audit import audit as native
    from receipt import receipt
    model=model.resolve()
    profile=json.loads((src/"profile.json").read_text())
    require(len(profile)==6,"source manifest")
    for name,h in profile.items():
        require(digest(REPO/name)==h["base"] and digest(src/name)==h["profile"],name)
    ref=json.loads((REPO/"docs/native_schedule_layer.json").read_text())
    result=receipt(run/"native_layer")
    physical=native(run,model,(src/"lint.log").read_text(),(src/"slang.log").read_text())
    require(physical["exact_fixed_point_values"]==374592 and
            physical["sram_sha256"]==json.loads((REPO/"docs/native_asap7_matrix.json").read_text())["sram_sha256"],
            "wrong simulation inputs")
    require(result["image_sha256"].keys()==ref["image_sha256"].keys(),"image set")
    for f,h in ref["image_sha256"].items():
        require((result["image_sha256"][f]==h)==(f!="linear.hex"),"unexpected image "+f)
    for seed in ("9710","9711","9712"):
        test=result["tests"][seed]
        original=ref["tests"][seed]
        require(test["trace_sha256"]==original["trace_sha256"],"trace "+seed)
        for k in ("kv_reads","kv_writes","issue","commit"):
            require(test["counts"][k]==original["counts"][k],k)
    top=linear/"linear_vliw"
    image=digest(top/"linear.hex")
    require(image==result["image_sha256"]["linear.hex"],"native vs standalone kernel")
    comp=(top/"compile.log").read_text()
    require("Version X-2025.06-SP1_Full64" in comp and "+define+SYNTH_ASAP7_SRAM" in comp.splitlines()[0]
            and str(model) in comp.splitlines()[0] and "uvm-1.2" in comp.splitlines()[0] and
            not re.search(r"^(?:Error|Warning|Fatal)[-:]",comp,re.M),"linear compile")
    good=top/"01_linear_test_9700/sim.log"
    s=good.read_text()
    require("[NEW_UVM_PASS] dots=1024 issue=768 commit=768" in s and
            all(re.search("^UVM_"+k+r"\s*:\s*0\s*$",s,re.M) for k in ("ERROR","FATAL")),"linear outcome")
    subprocess.run(["sha256sum","--quiet","-c","inputs.sha256"],cwd=cross,check=True)
    models=[line.split(None,1)[0] for line in (cross/"inputs.sha256").read_text().splitlines()]
    require(len(models)==4 and models[0]==ref["image_sha256"]["linear.hex"] and
            models[2:]==[image,digest(top/"simv")],"wrong crossed pair")
    negatives={}
    for key,path in (("drop_delayed_send",top/"02_linear_test_9701/sim.log"),
                     ("old_image",cross/"old_image/sim.log"),("new_image",cross/"new_image/sim.log")):
        s=path.read_text()
        require(len(re.findall(r"^UVM_FATAL .*\[TRANSPORT\]",s,re.M))==1 and
                re.search(r"^UVM_FATAL +: +1$",s,re.M) and
                re.search(r"^UVM_ERROR +: +0$",s,re.M) and "NEW_UVM_PASS" not in s,key)
        negatives[key]=digest(path)
    return dict(host="rgsver/node02",cpus="38-39",profile=profile,period_claim=False,default=False,
                linear=dict(ii=4,transactions=48,delayed_words=144,send=12,write=24,read=25,
                            commit=27,reply=28,dots=1024,issue=768,retire=768,
                            log_sha256=digest(good),transport_rejected=negatives),
                tools=physical,native=result)


if __name__=="__main__":
    print(json.dumps(audit(*map(Path,sys.argv[1:])),indent=2,allow_nan=False))
