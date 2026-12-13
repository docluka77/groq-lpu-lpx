"""Read closed full-width batches without treating an incomplete log as PASS."""
from pathlib import Path
import json
import re
import sys
from check import require, stats


def observe(root, log, width, steps):
    data = log.read_bytes()
    text = data[:data.rfind(b"\n")+1].decode()
    require(not re.search(r"^UVM_(FATAL|ERROR) .*\[|^Error-|^Fatal-",text,re.M), "failed run")
    counts = [0]*width
    starts, rows = [], []
    pending = 0
    last = 0
    for line in text.splitlines():
        if line.startswith("ADMIT "):
            m,t = re.fullmatch(r"ADMIT mask=(\w+) cycle=(\d+)",line).groups()
            require(not pending and int(m,16)==(1<<width)-1 and int(t)>last and
                    len(starts)<steps, "unexpected batch")
            pending=int(m,16)
            last=int(t)
            starts.append(last)
            rows.append([None]*width)
        elif line.startswith("PREDICT "):
            u,p,token,t=map(int,re.fullmatch(
                r"PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)",line).groups())
            require(u<width and pending & (1<<u) and counts[u]==p and last<t, "order violation")
            rows[-1][u]=(token,t)
            pending ^= 1<<u
            counts[u]+=1
            last=t
    for u,n in enumerate(counts):
        with (root/f"ref{u}.hex").open() as f:
            for i in range(n):
                x=int(next(f))
                if i>=15:
                    require(x==rows[i-1][u][0],"broken autoregressive chain")
                for _ in range(62):
                    line=next(f)
                require(rows[i][u][0]==int(line.split()[-1]),"incorrect token")
    full=min(counts)
    checkpoints=[]
    for length in sorted({32,64,128,256,512,full}):
        if length<=15 or length>full:
            continue
        gaps=[rows[p][u][1]-rows[p-1][u][1] for p in range(15,length) for u in range(width)]
        span=max(t for _,t in rows[length-1])-starts[15]+1
        checkpoints.append(dict(positions=length,decode_per_mcycle=len(gaps)*1e6/span,gap=stats(gaps)))
    return dict(state="PREFIX_ONLY",observed=sum(counts),expected=width*steps,
                full_positions=full,checkpoints=checkpoints)


if __name__=="__main__":
    root,log,width,steps=sys.argv[1:]
    print(json.dumps(observe(Path(root),Path(log),int(width),int(steps)),indent=2))
