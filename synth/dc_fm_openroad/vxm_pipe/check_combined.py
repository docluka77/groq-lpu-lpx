"""Check the combined hardware and images against each single-change run."""
from pathlib import Path
import json
import re
import sys

REPO=Path(__file__).resolve().parents[3]


def check(src,run,model):
    sys.path.insert(0,str(src/"synth/dc_fm_openroad"))
    from native_replay_audit import audit
    from native_bank_grt import require,file_hash
    from receipt import receipt

    def doc(key):
        return json.loads((REPO/"docs"/("native_"+key+".json")).read_text())
    base=doc("schedule_layer")
    kv=doc("kv_pipe")["native_layer"]
    vx=doc("vxm_pipe")
    manifest=json.loads((REPO/"synth/dc_fm_openroad/kv_pipe/sources.json").read_text())
    require(not (manifest.keys() & vx["profile"].keys()),"overlapping edits")
    manifest.update(vx["profile"])
    require(manifest==json.loads((src/"combined.json").read_text()),"manifest")
    for f,h in manifest.items():
        require(file_hash(REPO/f)==h["base"] and file_hash(src/f)==h["profile"],"changed source "+f)
    tools=audit(run,model,(src/"lint.log").read_text(),(src/"slang.log").read_text())
    require(tools==vx["tools"],"different tool or SRAM setup")
    result=receipt(run/"native_layer")
    images=dict(kv["image_sha256"])
    images["linear.hex"]=vx["native"]["image_sha256"]["linear.hex"]
    require(result["image_sha256"]==images and result["program_rows_and_writes"]==kv["program_rows_and_writes"],
            "different outer program or arithmetic kernel")
    table={}
    for seed in ("9710","9711","9712"):
        cases=[d["tests"][seed] for d in (base,kv,vx["native"],result)]
        for key in ("verdict","ids","trace_sha256","exact_values"):
            require(all(cases[0][key]==c[key] for c in cases),seed+" "+key)
        counts=[c["counts"] for c in cases]
        # The sink deasserts ready on every fifth cycle. The extra VXM
        # stage shifts response phase. Check stalls against matched VXM timing.
        require(counts[0]["stalls"]==counts[1]["stalls"] and counts[2]["stalls"]==counts[3]["stalls"],
                "KV prime changed output stalls "+seed)
        require(counts[3]["busy"]-counts[2]["busy"]==counts[1]["busy"]-counts[0]["busy"]==640,
                "unexpected KV fill count "+seed)
        for key in counts[0]:
            if key not in ("commands","busy","stalls"):
                require(len({c[key] for c in counts})==1,seed+" "+key)
        require(counts[1]["commands"]==counts[3]["commands"],"command count "+seed)
        table[seed]=dict(zip(("default","kv","vxm","both"),[c["busy"] for c in counts]))
    bad=run/"corrupt"
    original=run/"native_layer/story"
    for f in ("linear.hex","tokens.hex","banked.hex"):
        require(file_hash(bad/f)==file_hash(original/f),"negative "+f)
    def rows(f):
        return [tuple(int(x,16) for x in line.split()) for line in (f/"full.hex").read_text().splitlines()]
    a,b=rows(original),rows(bad)
    require(len(a)==len(b) and [(i,j,w^v) for (i,w),(j,v) in zip(a,b) if i!=j or w!=v]==[(489*8+1,489*8+1,1<<48)],
            "wrong injected tag")
    s=(bad/"sim.log").read_text()
    require(re.findall(r"^UVM_FATAL .*?\[DEVICE\] pc=(\d+) ",s,re.M)==["490"] and "NEW_UVM_PASS" not in s and
            re.search(r"^UVM_FATAL\s*:\s*1\s*$",s,re.M) and re.search(r"^UVM_ERROR\s*:\s*0\s*$",s,re.M),"negative tag")
    return dict(host="rgsver/node02",cpus="38-39",jobs=1,profile="two-stage programmed VXM and two-cycle KV",
                manifest_sha256=file_hash(src/"combined.json"),tools=tools,negative_9715=dict(head=1,bank=0,pc=490,
                log_sha256=file_hash(bad/"sim.log")),busy_cycles=table,native=result)


if __name__=="__main__":
    print(json.dumps(check(*(Path(p).resolve() for p in sys.argv[1:])),indent=2,allow_nan=False))
