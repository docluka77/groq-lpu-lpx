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


# decode_pool/tb.sv prints these in order within an edge. The active
# output port can retire only one user, even when a grant also fires.
FORMATS = {
    "ADMIT": r"ADMIT mask=([0-9a-fA-F]+) cycle=(\d+)",
    "BATCH": r"BATCH mask=([0-9a-fA-F]+) cycle=(\d+)",
    "PREDICT": r"PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)",
    "REPLACE": r"REPLACE user=(\d+) ref=(\d+) cycle=(\d+)",
}


def read_events(text, quota, variable, *, rolling=False):
    """Validate the common 16-lane log protocol before replaying ownership."""
    events, eligible, deadline = [], [], []
    retired = [0] * len(quota)
    roll = None
    last = (-1, -1)
    for line in text.splitlines():
        op = line.partition(" ")[0]
        if op == "USER":
            m = re.fullmatch(r"USER u=(\d+) quota=(\d+) first=(\d+)", line)
            require(m and not events, "invalid USER record")
            u, size, first = map(int, m.groups())
            require(u == len(eligible) < 16 and size == (quota[u] if u < len(quota) else 0),
                    "lane or quota mismatch")
            require(28526 <= first <= 28526 + (30000 if variable and u else 0), "initial eligibility")
            eligible.append(first)
            deadline.append(first)
        elif op == "ROLL":
            m = re.fullmatch(r"ROLL prefetched=(\d+) replacements=(\d+)", line)
            require(m and roll is None and events, "invalid ROLL summary")
            roll = tuple(map(int, m.groups()))
        elif op in FORMATS:
            m = re.fullmatch(FORMATS[op], line)
            require(m and len(eligible) == 16 and roll is None, f"invalid event: {line}")
            t = int(m.groups()[-1])
            key = (t, tuple(FORMATS).index(op))
            require(key > last, f"duplicate or reordered event: {line}")
            last = key
            if op in ("ADMIT", "BATCH"):
                mask = int(m[1], 16)
                require(0 < mask < 1 << len(quota), "bad mask width")
                if op == "ADMIT":
                    for u in range(len(quota)):
                        if mask >> u & 1:
                            require(t >= eligible[u], "early admission")
                            # Rolling decoders immediately grant an idle lane.
                            # Barrier runs may wait for peers or matrix reload.
                            if rolling:
                                require(t <= deadline[u],
                                        f"late admission user={u} cycle={t} deadline={deadline[u]}")
                args = (mask,)
            else:
                args = tuple(map(int, m.groups()[:-1]))
                u = args[0]
                require(u < len(quota), "invalid owner")
                if op == "PREDICT":
                    # The bench uses the lifetime retirement count, even
                    # across REPLACE. Its unlogged random delay is 0..22000.
                    paused = variable and (retired[u] + u) % 7 == 3
                    eligible[u] = t + (40000 if paused else 1)
                    deadline[u] = eligible[u] + (22000 if paused else 0)
                    retired[u] += 1
            events.append((op, args, t))
    require(events, "missing decode events")
    require(retired == quota, "retirement quota mismatch")
    return events, roll


def aligned_window(history):
    """Feedback retirements must all fall after the final prompt retirement."""
    boundary = max(lane[14] for lane in history)
    require(min(lane[15] for lane in history) > boundary, "overlapping retirement windows")
    span = max(lane[-1] for lane in history) - boundary
    return dict(aligned_cycles=span,
                aligned_per_mcycle=1e6 * sum(len(lane) - 15 for lane in history) / span)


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
    # Seed 8940 is shared by the rolling control and barrier/reload runs.
    rolling = seed in (8960, 8961) or bool(re.search(r"^ROLL ", text, re.M))
    events, roll = read_events(text, quota, variable, rolling=rolling)
    # The rolling single-user controls in base_pool, tail_pool and
    # decode_rolling/single.py also use this barrier checker.
    if roll is not None or seed in (8960, 8961):
        require(width == 1 and roll == (0, 0), "unexpected single-user overlap or replacement")
        launches = [(args, c) for op, args, c in events if op == "BATCH"]
        require(launches == [(args, c) for op, args, c in events if op == "ADMIT"],
                "single-user launch mismatch")
    for op, args, c in events:
        if op == "BATCH":
            require(roll is not None, "unexpected barrier launch")
            continue
        require(op != "REPLACE", "unexpected context replacement")
        if op == "ADMIT":
            m, = args
            require(not pending and last<c and 0<m<(1<<width), "invalid grant")
            require(variable or m==(1<<width)-1, "wrong fixed width")
            pending={u:c for u in range(width) if m & (1<<u)}
            masks.append(m)
            starts.append(c)
            last=c
        elif op == "PREDICT":
            u, pos, winner = args
            require(u in pending and pos == len(history[u]) < quota[u] and c > last,
                    "unknown or stale retirement")
            require(winner==gold[u][pos], "wrong prediction")
            latency=c-pending.pop(u)+1
            elapsed.append(latency)
            if pos>=15:
                feedback.append(latency)
            history[u].append(c)
            last=c
    require(not pending and list(map(len,history))==quota, "lost requests")
    n,b=sum(quota),len(starts)
    target=dict(requests=n,retired=n,batches=b,singles=sum(m & (m-1) == 0 for m in masks),
                checks=n*5524,transfers=n*3144,
                tiles=b*131,overlap=b*2080,local_writes=(16*b+n)*1048,
                replay=1048*b if variable or replay else 0)
    require(all(counts[k]==v for k,v in target.items()),"traffic totals")
    require(counts["cycles"]==last+40 and starts[0]==28526, "image or drain mismatch")
    if variable:
        require(len(set(masks))>=4 and len(set(quota))>1,"no churn")
    result=dict(seed=seed,users=width,quota=quota,counts=counts,feedback_tokens=len(feedback),
                distinct_masks=len(set(masks)),
                grant_to_retire=stats(elapsed),feedback_latency=stats(feedback),
                first=starts[0],last=last,resident_per_mcycle=1e6*n/(last-starts[0]+1),
                all_per_mcycle=1e6*n/counts["cycles"])
    if not variable:
        result.update(aligned_window(history))
        result["decode_per_mcycle"]=1e6*len(feedback)/(last-starts[15]+1)
        result["decode_cycles"]=last-starts[15]+1
        result["token_gap"]=stats([t[p]-t[p-1] for t in history for p in range(15,steps)])
    return result


if __name__=="__main__":
    root=Path(sys.argv[1])
    cases=[audit(root,8940,1,32),audit(root,8941,16,32),audit(root,8942,16,24,True)]
    (root/"steady.json").write_text(json.dumps(cases,indent=2)+"\n")
    print("STEADY_OK",sum(sum(c["quota"]) for c in cases))
