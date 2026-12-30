"""Create a timed-block cut only at byte-identical MXM boundaries."""
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import sys
from native_bank_grt import require,file_hash
from native_cluster_rebind import read_doc
from native_memory_bind import BLOCK,HEADER
from native_gate_storage import INSTANCE


def cut(src,chip,net):
    part=read_doc("lpu_floorplans")["partitions"][chip]
    require(chip==part["chip"] and file_hash(src)==part["sha256"]["lpu.v"],"source drift")
    data=src.read_bytes()
    mods={HEADER.findall(m[0])[0]:m[0] for m in BLOCK.finditer(data)}
    require(len(mods)==part["definitions"] and sum(map(len,mods.values()))==len(data),"unparsed module")
    mul,=[k for k in mods if k.startswith(br"\groq_mxm_mul8s$")]
    mbody=mods.pop(mul).replace(b"module "+mul+b" ",b"module groq_native_mul ",1)
    keys=[k for k in mods if k.startswith(br"\groq_mxm_slice$")]
    top=b"groq_native_lpu"
    expected=read_doc("mxm_reuse")["physical_input_sha256"]
    for child in keys:
        mxm=mods.pop(child).replace(b"module "+child+b" ",b"module groq_native_mxm ",1)
        mxm=mxm.replace(b"  "+mul+b" ",b"  groq_native_mul ")
        require(sha256(mbody+mxm).hexdigest()==expected,"distinct MXM implementation at "+child.decode())
        mods[top]=mods[top].replace(b"  "+child+b" ",b"  groq_native_mxm ")
    seen={}
    def expand(key):
        if key not in seen:
            total=Counter()
            for n,v in Counter(INSTANCE.findall(mods[key])).items():
                if n in (b"groq_native_lmem",b"groq_native_mxm") or n.endswith(b"_ASAP7_75t_R"):
                    total[n]+=v
                else:
                    for typ,count in expand(n).items():
                        total[typ]+=v*count
            seen[key]=total
        return seen[key]
    cells=expand(top)
    require(len(seen)==len(mods) and cells.pop(b"groq_native_lmem")==2 and cells.pop(b"groq_native_mxm")==2,
            "incomplete block cut")
    require(sum(cells.values())==part["standard_cells"]-2*445256==422454,"logic inventory")
    with net.open("xb") as fp:
        for body in mods.values():
            fp.write(body)
    return dict(chip=chip,source_sha256=file_hash(src),cut_sha256=file_hash(net),mxm_sha256=expected,
                definitions=len(mods),memories=2,mxms=2,standard_cells=sum(cells.values()),
                master_counts={k.decode():n for k,n in sorted(cells.items())})


if __name__=="__main__":
    print(json.dumps(cut(Path(sys.argv[1]),int(sys.argv[2]),Path(sys.argv[3])),indent=2))
