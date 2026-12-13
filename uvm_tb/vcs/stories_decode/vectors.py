"""Independent single-position fixed model and batched FP32 teacher."""
import json, os, sys
from pathlib import Path
import numpy as np
import torch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from stories_layer.reference import fixed, norm, program, quant, linear, rnd, expo, sig, emit_words
from stories_head.vectors import read_assets, prefill, pack


def generate(out, pool=False, steps=4):
    m,tok=read_assets(Path(os.environ["STORIES_MODEL"]))
    params=[]
    theta=np.arange(512)[:,None]*10000.**(-np.arange(4)[None,:]/4)
    table=np.rint(np.stack((np.cos(theta),np.sin(theta)),axis=-1)*32768).astype(np.int64)
    emb=fixed(m["emb"])
    w=m["emb"].double().numpy()
    head=np.rint(w*127/np.abs(w).max()).astype(np.int64)
    with (out/"image.hex").open("w") as f:
        for l in range(5):
            d=dict(qkv=quant(torch.cat([m[k][l] for k in ("q","k","v")])),
                   o=quant(m["o"][l]),ff=quant(torch.cat([m[k][l] for k in ("gate","up")])),
                   down=quant(m["down"][l]))
            params.append(d)
            path=out/f"layer{l}.hex"
            program(path,d,fixed(m["att"][l]),fixed(m["ff"][l]))
            f.write(path.read_text())
        for c in range(0,512,32):
            for s in range(8):
                i,j=16*(s%4),c+16*(s//4)
                for row in head[j:j+16,i:i+16].T:
                    print(pack(row,8),file=f)
        emit_words(f,fixed(m["norm"]))
        emit_words(f,emb)
        emit_words(f,table)
    assert len((out/"image.hex").read_text().splitlines())==28525
    prompts=("Once upon a time, there was a little girl named Lily who lived in a small house.",
             "One day a boy called Tom went to the park with his little dog and a ball.")
    if pool:
        prompts += tuple(name+" ran into the forest and saw a tall tree beside the little house at the end of the road."
                         for name in "Alice Ben Cat Daisy Emma Fox George Henry Iris Jane King Leo Max Nell".split())
    for user,text in enumerate(prompts):
        ids=([tok.bos_id()]+tok.encode(text))[:15]
        assert len(ids)==15
        cache=[[] for _ in range(5)]
        scores=[]
        with (out/f"ref{user}.hex").open("w") as f:
            def check(v):
                assert np.abs(v).max()<2**31
                print(" ".join(f"{int(a)&0xffffffff:x}" for a in v.flat),file=f)
            for p in range(steps if pool else 142):
                print(ids[p],file=f)
                x=emb[[ids[p]]]
                for l,d in enumerate(params):
                    h=norm(x,fixed(m["att"][l]))
                    q=linear(h,d["qkv"])
                    check(h);check(q)
                    u,v=q[0,:96].reshape(12,4,2).transpose(2,0,1)
                    co,si=table[p].T
                    q[0,:96]=rnd(np.stack((u*co-v*si,u*si+v*co),axis=-1),32768).reshape(-1)
                    check(q)
                    cache[l].append(q[0,64:].copy())
                    k,v=np.split(np.repeat(np.stack(cache[l]).reshape(p+1,8,8),2,axis=1),2,axis=1)
                    ss=np.einsum("hd,thd->ht",q[0,:64].reshape(8,8),k)
                    idx=rnd((ss.max(1,keepdims=True)-ss)*11585,1<<34)
                    att=np.where(idx<512,expo[idx.clip(0,511)],0)
                    outv=rnd(np.einsum("ht,thd->hd",att,v),att.sum(1,keepdims=True)).reshape(1,64)
                    check(outv)
                    x=x+linear(outv,d["o"])
                    check(x)
                    h=norm(x,fixed(m["ff"][l]))
                    both=linear(h,d["ff"])
                    check(h);check(both)
                    gate,up=np.split(both,2,axis=1)
                    idx=rnd(gate,128)+256
                    act=rnd(rnd(gate*np.where(idx<0,0,np.where(idx>512,65536,sig[idx.clip(0,512)])),65536)*up,4096)
                    x=x+linear(act,d["down"])
                    check(act);check(x)
                h=norm(x,fixed(m["norm"]))
                check(h)
                peak=max(1,int(np.abs(h).max()))
                logits=(rnd(h*127,peak) @ head.T)[0]
                scores.append(logits*peak*np.abs(w).max()/(4096*127**2))
                if p>=14:
                    ids.append(int(logits.argmax()))
                for j in range(32,513,32):
                    print(pack(logits[j-32:j],32),int(logits[:j].argmax()),file=f)
        if pool:
            continue
        fp=(prefill(m,ids[:-1]) @ m["emb"].T).numpy()
        diff=np.abs(fp-np.array(scores))
        report=dict(tokens=ids,generated=ids[15:],text=tok.decode(ids),fp_top1=int((fp.argmax(1)[14:]==ids[15:]).sum()),
                    mae=float(diff.mean()),max_error=float(diff.max()))
        (out/f"report{user}.json").write_text(json.dumps(report,indent=2))
        print("reference",user,len(ids),report["fp_top1"],flush=True)


if __name__=="__main__":
    steps = int(sys.argv[sys.argv.index("--steps")+1]) if "--steps" in sys.argv else 4
    if not 1 <= steps <= 512:
        raise ValueError("invalid reference length")
    generate(Path(sys.argv[1]), "--pool" in sys.argv[2:], steps)
