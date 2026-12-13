"""Rebuild admission, batch membership, replacement and retirement by lane."""
from pathlib import Path
from collections import Counter
import json
import re
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from decode_steady.check import require,stats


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
    early=0
    last=0
    for line in text.splitlines():
        if not line.startswith(('ADMIT ','BATCH ','REPLACE ','PREDICT ')):
            continue
        op,*parts=line.split()
        fields=dict(x.split('=') for x in parts)
        t=int(fields['cycle'])
        require(t>=last,'clock regression')
        last=t
        if op in ('ADMIT','BATCH'):
            mask=int(fields['mask'],16)
            require(0<mask<=65535,'bad width')
            if op=='ADMIT':
                if live or queued:
                    early+=bin(mask).count('1')
                for u in range(16):
                    if mask>>u&1:
                        require(u not in queued and u not in live,'double grant')
                        require(len(order[u])<quota[u],'over quota')
                        queued[u]=t
                        admissions[u].append(t)
            else:
                require(not live and mask==sum(1<<u for u in queued),'mismatched cohort')
                masks[mask]+=1
                live,queued=queued,{}
            continue
        u=int(fields['user'])
        require(0<=u<16,'invalid owner')
        split=1+u%3
        if op=='REPLACE':
            require(switch and u not in generations and len(order[u])==split and
                    order[u][-1]==t and int(fields['ref'])==(u+7)%16,'bad replacement')
            generations.add(u)
            continue
        require(u in live,'unmatched retirement')
        pos=len(order[u])-(split if u in generations else 0)
        ref=(u+7)%16 if u in generations else u
        require(int(fields['pos'])==pos and int(fields['id'])==pred[ref][pos],'bad token or history')
        start=live.pop(u)
        require(t>start,'early retirement')
        elapsed.append(t-start+1)
        order[u].append(t)
    count=sum(quota)
    require(not live and not queued and [len(o) for o in order]==quota,'lost retirement')
    require(len(generations)==16*int(switch) and early>0,'no rolling coverage')
    b=sum(masks.values())
    require(totals['cycles']==last+40 and min(t[0] for t in admissions)==28526,'load or drain')
    for key,n in dict(requests=count,retired=count,batches=b,checks=count*5524,
                      tiles=131*b,transfers=count*3144,overlap=2080*b,
                      replay=1048*b*int(switch),local_writes=1048*(16*b+count)).items():
        require(totals[key]==n,key)
    result=dict(seed=seed,counts=totals,distinct_masks=len(masks),replacements=len(generations),
                queued_before_drain=early,grant_to_retire=stats(elapsed))
    if not switch:
        require(masks=={65535:steps},'unexpected split')
        result['token_gap']=stats([o[k]-o[k-1] for o in order for k in range(15,steps)])
        result['decode_cycles']=last-min(x[15] for x in admissions)+1
        result['decode_per_mcycle']=16*(steps-15)*1e6/result['decode_cycles']
        result['aligned_cycles']=last-max(x[14] for x in order)
        result['aligned_per_mcycle']=16*(steps-15)*1e6/result['aligned_cycles']
    return result


if __name__=='__main__':
    root=Path(sys.argv[1])
    data=[run(root,s) for s in (8951,8941,8952)]
    (root/'rolling.json').write_text(json.dumps(data,indent=2)+'\n')
    print('ROLLING_OK',sum(x['counts']['retired'] for x in data))
