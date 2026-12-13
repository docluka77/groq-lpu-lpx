"""Compare two 16 x 512 runs driven from the same Stories vector directory."""
from pathlib import Path
import hashlib
import json
import re
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'uvm_tb/vcs'))
from decode_rolling.check import run
from decode_steady.check import audit,require


def trace(path):
    rows=re.findall(r'^PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)$',
                    path.read_text(),re.M)
    by_pos={}
    for row in rows:
        user,pos,token,t=map(int,row)
        require((user,pos) not in by_pos,'double retirement')
        by_pos[user,pos]=token,t
    require(len(by_pos)==8192,'incomplete retirement')
    # Include the barrier after the last prompt token, even if some
    # dense admissions took place before slot 15 returned.
    end=lambda pos:max(by_pos[user,pos][1] for user in range(16))
    span=end(511)-end(14)
    require(span>0,'invalid span')
    return sorted((u,p,v[0]) for (u,p),v in by_pos.items()),span


def compare(root,baseline,dense):
    a=audit(root,8943,16,512,path=baseline)
    b=run(root,8943,dense)
    x,old=trace(baseline)
    y,new=trace(dense)
    require(x==y,'different per-user sequences')
    require(old==a['decode_cycles'] and new==b['aligned_cycles'],'different windows')
    require(a['token_gap']['count']==b['token_gap']['count']==7952,'feedback count')
    return dict(baseline=a,dense=b,feedback_tokens=7952,gain=old/new,
                token_digest=hashlib.sha256(json.dumps(x).encode()).hexdigest(),
                image=hashlib.sha256((root/'image.hex').read_bytes()).hexdigest(),
                logs=[hashlib.sha256(p.read_bytes()).hexdigest() for p in (baseline,dense)])


if __name__=='__main__':
    print(json.dumps(compare(*map(Path,sys.argv[1:])),indent=2))
