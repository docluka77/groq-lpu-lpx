"""Audit each retirement against a full reference and the installed slot monitor."""
from pathlib import Path
import json,re,sys,hashlib
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from decode_steady.check import audit,require
from decode_rolling.check import run


def audit_slots(root,seed,result,tail):
    path,=root.glob(f'*_{seed}/sim.log')
    text=path.read_text()
    n,remainder=divmod(result['counts']['transfers'],8)
    require(n>0 and remainder==0,'invalid chip transfer count')
    rows=re.findall(r'^LIFETIME_RESULT chip=(\d+) issued=(\d+) retired=(\d+) left=([0-9a-fA-F]+)$',text,re.M)
    require(len(re.findall(r'^LIFETIME_RESULT\b',text,re.M))==8,'reservation record count')
    require(sorted((int(i),int(a),int(b),int(c,16)) for i,a,b,c in rows)==
            [(i,n,n,0) for i in range(8)],'leaked reservation')
    preload=130*result['counts']['batches'] if tail else 0
    rows=re.findall(r'^TAIL_RESULT chip=(\d+) restarts=(\d+) remaining=(\d+)$',text,re.M)
    require(len(re.findall(r'^TAIL_RESULT\b',text,re.M))==8,'preload record count')
    require(sorted(tuple(map(int,r)) for r in rows)==[(i,preload,0) for i in range(8)],
            'missing lookahead or unfinished preload')
    seq=re.findall(r'^PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=\d+$',text,re.M)
    require(len(seq)==result['counts']['retired'],'incomplete predictions')
    result.update(tail_per_chip=preload,predictions_sha256=hashlib.sha256(json.dumps(seq).encode()).hexdigest())
    return result


def check(root,tail):
    cases=[audit_slots(root,8960,audit(root,8960,1,32),tail)]
    if tail:
        cases.append(audit_slots(root,8961,audit(root,8961,1,32,replay=True),True))
        for seed in (8951,8952):
            cases.append(audit_slots(root,seed,run(root,seed),True))
    (root/'audit.json').write_text(json.dumps(cases,indent=2)+'\n')


if __name__=='__main__':
    check(Path(sys.argv[1]),True)
