"""Audit 16 x 512 token predictions with optional paired dense-schedule timing."""
from pathlib import Path
import hashlib
import json
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from tail_pool.check import audit_slots
from decode_rolling.check import run
from decode_steady.check import require
sys.path.insert(0,str(Path(__file__).resolve().parents[3]/'formal/matvec_schedule'))
from long_pair import trace


def compare(root, vectors, dense=None):
    test,=root.glob('*_batch_test_8943/sim.log')
    rows,span=trace(test)
    require([(u,p) for u,p,_ in rows]==[(u,p) for u in range(16) for p in range(512)],
            'incomplete retirement')
    new=audit_slots(root,8943,run(vectors,8943,test),True)
    require(new['aligned_cycles']==span and new['token_gap']['count']==7952,'window')
    inputs=['image']+['layer'+str(i) for i in range(5)]+['ref'+str(i) for i in range(16)]
    result=dict(candidate=new,predictions=len(rows),feedback_tokens=7952,
                token_digest=hashlib.sha256(json.dumps(rows).encode()).hexdigest(),
                inputs={s:hashlib.sha256((vectors/(s+'.hex')).read_bytes()).hexdigest() for s in inputs})
    if dense:
        ref=run(vectors,8943,dense)
        old,baseline=trace(dense)
        require(rows==old and baseline==ref['aligned_cycles'] and ref['token_gap']['count']==7952,
                'dense streams or measurement window')
        result.update(dense=ref,throughput_ratio=baseline/span,
                      cycles_saved=baseline-span)
    return result


if __name__=='__main__':
    root=Path(sys.argv[1])
    result=compare(root,Path(sys.argv[2]) if len(sys.argv)>2 else root,
                   Path(sys.argv[3]) if len(sys.argv)>3 else None)
    (root/'tail_long.json').write_text(json.dumps(result,indent=2)+'\n')
    print('TAIL_LONG_OK',result['predictions'])
