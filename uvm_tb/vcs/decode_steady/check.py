"""Reconstruct accepted/retired sets and measure closed-loop RTL throughput."""
from pathlib import Path
from math import ceil
import json
import re
import sys


def require(condition, msg):
    if not condition:
        raise ValueError(msg)


def stats(values):
    s = sorted(values)
    return dict(count=len(s), mean=sum(s)/len(s), p50=s[ceil(.50*len(s))-1],
                p99=s[ceil(.99*len(s))-1], worst=s[-1])


def audit(build, seed, width, steps, variable=False, path=None, replay=False):
    if path is None:
        path, = build.glob(f"*_batch_test_{seed}/sim.log")
    text = path.read_text()
    for tag in ("ERROR", "FATAL"):
        require(re.findall(rf"^UVM_{tag}\s*:\s*(\d+)\s*$", text, re.M)==["0"], tag)
    summary, = re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\] (.*)$", text, re.M)
    counts = {k:int(v) for k,v in re.findall(r"(\w+)=(\d+)", summary)}
    quota = [steps-(s%8 if variable else 0) for s in range(width)]
    gold = []
    for u, size in enumerate(quota):
        ref = []
        with (build/f"ref{u}.hex").open() as f:
            for p in range(size):
                token = int(next(f))
                if p>=15:
                    require(token==ref[-1], "reference history")
                for _ in range(62):
                    line = next(f)
                ref.append(int(line.split()[-1]))
        gold.append(ref)
    pending = {}
    history = [[] for _ in quota]
    elapsed,feedback,starts,masks = [],[],[],[]
    last=0
    for line in text.splitlines():
        if line.startswith("ADMIT "):
            m,c = re.fullmatch(r"ADMIT mask=([\da-fA-F]+) cycle=(\d+)",line).groups()
            m,c=int(m,16),int(c)
            require(not pending and last<c and 0<m<(1<<width), "invalid grant")
            require(variable or m==(1<<width)-1, "wrong fixed width")
            pending={u:c for u in range(width) if m & (1<<u)}
            masks.append(m)
            starts.append(c)
            last=c
        elif line.startswith("PREDICT "):
            u,pos,winner,c = map(int,re.fullmatch(
                r"PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)",line).groups())
            require(u in pending and pos==len(history[u]) and c>last, "unknown or stale retirement")
            require(winner==gold[u][pos], "wrong prediction")
            latency=c-pending.pop(u)+1
            elapsed.append(latency)
            if pos>=15:
                feedback.append(latency)
            history[u].append(c)
            last=c
    require(not pending and list(map(len,history))==quota, "lost requests")
    n,b=sum(quota),len(starts)
    target=dict(requests=n,retired=n,batches=b,checks=n*5524,transfers=n*3144,
                tiles=b*131,overlap=b*2080,local_writes=(16*b+n)*1048,
                replay=1048*b if variable or replay else 0)
    require(all(counts[k]==v for k,v in target.items()),"traffic totals")
    require(counts["cycles"]==last+40 and starts[0]==28526, "image or drain mismatch")
    if variable:
        require(len(set(masks))>=4 and len(set(quota))>1,"no churn")
    result=dict(seed=seed,users=width,quota=quota,counts=counts,distinct_masks=len(set(masks)),
                grant_to_retire=stats(elapsed),feedback_latency=stats(feedback),
                first=starts[0],last=last,resident_per_mcycle=1e6*n/(last-starts[0]+1),
                all_per_mcycle=1e6*n/counts["cycles"])
    if not variable:
        result["decode_per_mcycle"]=1e6*len(feedback)/(last-starts[15]+1)
        result["decode_cycles"]=last-starts[15]+1
        result["token_gap"]=stats([t[p]-t[p-1] for t in history for p in range(15,steps)])
    return result


if __name__=="__main__":
    root=Path(sys.argv[1])
    cases=[audit(root,8940,1,32),audit(root,8941,16,32),audit(root,8942,16,24,True)]
    (root/"steady.json").write_text(json.dumps(cases,indent=2)+"\n")
    print("STEADY_OK",sum(sum(c["quota"]) for c in cases))
