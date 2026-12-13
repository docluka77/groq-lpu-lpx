"""Modulo scheduler for the local eight-chip accumulator-byte kernel."""
from pathlib import Path
import argparse
import json
import math

RTL=Path(__file__).resolve().parents[2]/'rtl/groq_matvec_cluster.sv'
BEGIN='    // BEGIN generated matrix schedule'
END='    // END generated matrix schedule'
# Producer, propagation time. Only an arrival-cycle read is legal.
ARCS={'EXEC':('FETCH',4),'ACC':('EXEC',2),'QUANT':('ACC',1),
      'SEND':('QUANT',4),'RELEASE':('SEND',4),'WRITE':('RELEASE',8),
      'READ':('WRITE',1),'COMMIT':('READ',2),'REPLY':('COMMIT',1)}
RESOURCES=(('CLEAR','EXEC'),('WRITE','READ'),('SEND','REPLAY'))

def slots():
    d={'FETCH':0}
    for op,(parent,delay) in ARCS.items():
        d[op]=d[parent]+delay
    d['CLEAR']=d['EXEC']-1
    d['REPLAY']=d['SEND']+1
    return d

def check(d,ii,warm,depth,snapshot):
    if ii<=0 or d['FETCH']!=0:
        raise ValueError('issue grid')
    for op,(parent,delay) in ARCS.items():
        if d[op]!=d[parent]+delay:
            raise ValueError('missed arrival '+op)
    if d['CLEAR']+1!=d['EXEC'] or d['REPLAY']!=d['SEND']+1:
        raise ValueError('non-adjacent reservation')
    if warm<16 or warm+d['CLEAR']<20:
        raise ValueError('weight collision')
    for pair in RESOURCES:
        if len({d[op]%ii for op in pair})!=len(pair):
            raise ValueError('resource collision '+pair[0])
    # The next clear reaches the live accumulator two cycles after dispatch.
    sample=d['QUANT']-int(snapshot)
    if not d['ACC']<=sample<ii+d['CLEAR']+2:
        raise ValueError('accumulator overwritten')
    if math.ceil(d['REPLY']/ii)>depth:
        raise ValueError('return credits')

def solve(snapshot,depth):
    d=slots()
    for ii in (1,2,4,8,16,32):
        for warm in range(33):
            try:
                check(d,ii,warm,depth,snapshot)
            except ValueError:
                continue
            return dict(ii=ii,warm=warm,depth=depth,snapshot=snapshot,slots=d)
    raise ValueError('unschedulable')

def reject_mutations():
    rejected=[]
    for op,ii,warm,depth,snap,error in [
        (None,1,17,32,True,'resource collision'),
        (None,2,16,16,True,'weight collision'),
        (None,2,17,16,False,'accumulator overwritten'),
        (None,2,17,8,True,'return credits')]+[
        (op,2,17,16,True,'missed arrival') for op in ARCS]:
        d=slots()
        if op:d[op]+=1
        try:check(d,ii,warm,depth,snap)
        except ValueError as exc:
            if not str(exc).startswith(error):raise
            rejected.append(str(exc))
        else:raise ValueError('accepted invalid schedule')
    return rejected

def tail_schedule(d):
    # Search a west-port restart after the last fetch. The four-cycle
    # propagation must place the new load strictly after the last exec.
    for gap in range(1, d['REPLY']):
        reads=set(range(gap,gap+16))
        loads={t+d['EXEC'] for t in reads}
        if min(loads)<=d['EXEC'] or 0 in reads:
            continue
        for rearm in range(33):
            if gap+rearm<=max(reads):
                continue
            if gap+rearm+1+d['CLEAR']<=max(loads):
                continue
            return dict(first_read=gap,rearm=rearm)
    raise ValueError("no tail schedule")


def emit():
    fast=solve(True,16)
    normal=solve(False,8)
    d=fast['slots']
    fields=dict(d,REARM=tail_schedule(d)['rearm'],READBACK=d['COMMIT'],FIRST_WARM=fast['warm'],
                FAST_II=fast['ii'],BASE_II=normal['ii'])
    return '\n'.join([BEGIN]+['    localparam int '+('' if k=='READBACK' else 'AT_')+
          k+'='+str(v)+';' for k,v in fields.items()]+[END])

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('--write',action='store_true')
    args=ap.parse_args()
    text=RTL.read_text()
    if text.count(BEGIN)!=1 or text.count(END)!=1:raise ValueError('missing marker')
    new=text[:text.index(BEGIN)]+emit()+text[text.index(END)+len(END):]
    if args.write:RTL.write_text(new)
    elif text!=new:raise ValueError('stale RTL constants')
    print(json.dumps(dict(dense=solve(True,16),live=solve(False,8),
           negative=reject_mutations()),indent=2))
