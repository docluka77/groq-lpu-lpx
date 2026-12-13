from pathlib import Path
import sys,re,json
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from decode_rolling.check import run
root=Path(sys.argv[1])
results=[]
for seed in (8951,8941,8952):
    r=run(root,seed)
    text=next(root.glob(f'*_{seed}/sim.log')).read_text()
    n=r['counts']['transfers']//8
    slots=re.findall(r'^LIFETIME_RESULT chip=(\d+) issued=(\d+) retired=(\d+) left=([0-9a-fA-F]+)$',text,re.M)
    if sorted((int(c),int(i),int(o),int(l,16)) for c,i,o,l in slots)!=[(c,n,n,0) for c in range(8)]:
        raise ValueError((seed,'live transfers at exit or wrong totals',slots))
    results.append(r)
(root/'checked.json').write_text(json.dumps(results,indent=2)+'\n')
print('SCHEDULE_OK',sum(r['counts']['transfers'] for r in results))
