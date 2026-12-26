"""Rebuild admission, batch membership, replacement and retirement by lane."""
from pathlib import Path
from collections import Counter
import json
import re
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from decode_steady.check import aligned_window, read_events, require, stats


def run(root,seed,path=None):
    if path is None:
        path,=root.glob(f'*_batch_test_{seed}/sim.log')
    text=path.read_text()
    for level in ('ERROR','FATAL'):
        require(re.findall(r'^UVM_'+level+r'\s*:\s*(\d+)\s*$',text,re.M)==['0'],level)
    summary,=re.findall(r'^UVM_INFO .*\[NEW_UVM_PASS\] (.*)$',text,re.M)
    totals={k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',summary)}
    steps=512 if seed==8943 else 32
    pred=[]
    for u in range(16):
        lane=[]
        with (root/f'ref{u}.hex').open() as f:
            for pos in range(steps):
                token=int(next(f))
                if pos>=15:
                    require(token==lane[-1],'wrong feedback reference')
                for _ in range(62):
                    row=next(f)
                lane.append(int(row.split()[-1]))
        pred.append(lane)
    quota={8951:[4]*16,8941:[32]*16,8943:[512]*16,8952:[24-i%8 for i in range(16)]}[seed]
    switch=seed not in (8941,8943)
    generations=set()
    queued={}
    live={}
    order=[[] for _ in range(16)]
    admissions=[[] for _ in range(16)]
    masks=Counter()
    elapsed=[]
    early = launch_join = feedback = 0
    launch_due = replacement = None
    launched = 0
    events, roll = read_events(text, quota, seed == 8952, rolling=True)
    for op, args, t in events:
        if replacement is not None:
            require(op == "REPLACE" and (*args, t) == replacement, "missing or wrong replacement")
            generations.add(args[0])
            replacement = None
            continue
        require(op != "REPLACE", "unexpected replacement")
        if launch_due is not None:
            require(t == launch_due and op in ("ADMIT", "BATCH"), "missed batch launch")
        if op in ("ADMIT", "BATCH"):
            mask, = args
            if op == "ADMIT":
                if live:
                    early += bin(mask).count("1")
                else:
                    # When the old group has drained, this grant launches
                    # immediately. The bench still counts it as prefetched
                    # if a peer was queued before this edge.
                    if queued:
                        launch_join += bin(mask).count("1")
                    launch_due = t
                for u in range(16):
                    if mask>>u&1:
                        require(u not in queued and u not in live,'double grant')
                        require(len(order[u])<quota[u],'over quota')
                        queued[u]=t
                        admissions[u].append(t)
            else:
                require(not live and t == launch_due and mask == sum(1 << u for u in queued),
                        "mismatched cohort or launch time")
                masks[mask] += 1
                live, queued = queued, {}
                launched, launch_due = t, None
            continue
        u, logged_pos, token = args
        split = 1 + u % 3
        require(u in live and t > launched, "unmatched or early retirement")
        pos=len(order[u])-(split if u in generations else 0)
        ref=(u+7)%16 if u in generations else u
        require(logged_pos == pos and token == pred[ref][pos],'bad token or history')
        start=live.pop(u)
        require(t>start,'early retirement')
        elapsed.append(t-start+1)
        order[u].append(t)
        feedback += int(pos >= 15)
        if switch and len(order[u]) == split:
            replacement = (u, (u + 7) % 16, t)
        if not live and queued:
            launch_due = t + 1
    require(replacement is None and launch_due is None, "incomplete transition")
    require(roll == (early + launch_join, len(generations)), "ROLL counters")
    count=sum(quota)
    require(not live and not queued and [len(o) for o in order]==quota,'lost retirement')
    require(len(generations)==16*int(switch) and early>0,'no rolling coverage')
    last = max(o[-1] for o in order)
    b=sum(masks.values())
    singles = sum(n for mask, n in masks.items() if mask & (mask - 1) == 0)
    require(totals['cycles']==last+40 and min(t[0] for t in admissions)==28526,'load or drain')
    for key,n in dict(requests=count,retired=count,batches=b,singles=singles,checks=count*5524,
                      tiles=131*b,transfers=count*3144,overlap=2080*b,
                      replay=1048*b*int(switch),local_writes=1048*(16*b+count)).items():
        require(totals[key]==n,key)
    # Keep the historical busy-based aggregate. Only the first component
    # here overlaps a still-live previous batch.
    result=dict(seed=seed,counts=totals,distinct_masks=len(masks),replacements=len(generations),
                queued_before_drain=early + launch_join,admitted_while_live=early,
                joined_at_launch=launch_join,feedback_tokens=feedback,grant_to_retire=stats(elapsed))
    if not switch:
        require(masks=={65535:steps},'unexpected split')
        result['token_gap']=stats([o[k]-o[k-1] for o in order for k in range(15,steps)])
        result['decode_cycles']=last-min(x[15] for x in admissions)+1
        result['decode_per_mcycle']=16*(steps-15)*1e6/result['decode_cycles']
        result.update(aligned_window(order))
    return result


if __name__=='__main__':
    root=Path(sys.argv[1])
    data=[run(root,s) for s in (8951,8941,8952)]
    (root/'rolling.json').write_text(json.dumps(data,indent=2)+'\n')
    print('ROLLING_OK',sum(x['counts']['retired'] for x in data))
