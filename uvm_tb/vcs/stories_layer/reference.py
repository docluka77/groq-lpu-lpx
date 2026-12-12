"""Full-dimensional matrix oracle and host configuration for a Stories260K layer."""
import json
import math
import os
from pathlib import Path
import sys

import numpy as np
import torch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from stories_head.vectors import read_assets, pack, prefill

ONE=4096
angle=np.arange(16)[:,None]*10000.**(-np.arange(4)[None,:]/4.)
rope=np.rint(np.stack((np.cos(angle),np.sin(angle)),axis=2)*32768).astype(np.int64)
expo=np.rint(np.exp(-np.arange(512)/32)*65536).astype(np.int64)
sig=np.rint(65536/(1+np.exp(-np.arange(-256,257)/32))).astype(np.int64)


def rnd(v,d):
    return np.sign(v)*((np.abs(v)+d//2)//d)


def fixed(t):
    return np.rint(t.double().numpy()*ONE).astype(np.int64)


def quant(t):
    step=t.double().numpy()
    scales=np.maximum(np.abs(step).max(1),1e-12)/127
    return np.rint(step/scales[:,None]).astype(np.int64),np.rint(scales*(1<<24)).astype(np.int64)


def norm(x,g):
    d=np.array([math.isqrt(int(n)) for n in (x*x).sum(1)//64+168],dtype=np.int64)
    return rnd(x*g,d[:,None])


def linear(x,pair):
    w,sc=pair
    peak=np.maximum(1,np.abs(x).max(1,keepdims=True))
    q=rnd(x*127,peak)
    # Integer reference always uses the unpartitioned matrix. No DMA
    # addresses, tag format or partial byte order enter these results.
    dot=q @ w.T
    if int(np.abs(dot).max())*int(peak.max())*int(sc.max())>=2**63:
        raise OverflowError("scaling product")
    return rnd(dot*peak*sc,127<<24)


def rotate(x):
    a,b=x.reshape(16,-1,4,2).transpose(3,0,1,2)
    co,si=rope.transpose(2,0,1)[:,:,None,:]
    return rnd(np.stack([a*co-b*si,a*si+b*co],axis=-1),32768).reshape(16,-1)


def attention(y):
    q=y[:,:64].reshape(16,8,8)
    k=np.repeat(y[:,64:96].reshape(16,4,8),2,axis=1)
    v=np.repeat(y[:,96:128].reshape(16,4,8),2,axis=1)
    scores=np.einsum("thd,shd->hts",q,k)
    mask=np.tril(np.ones((16,16),dtype=bool))
    maximum=np.where(mask,scores,-2**60).max(-1,keepdims=True)
    idx=rnd((maximum-scores)*11585,1<<34)
    weight=np.where(mask & (idx<512),expo[idx.clip(0,511)],0)
    result=rnd(np.einsum("hts,shd->thd",weight,v),weight.sum(-1).T[:,:,None])
    return result.reshape(16,64)


def emit_words(f,a):
    for row in np.asarray(a).reshape(-1,4):
        print(pack(row,32),file=f)


def program(path,params,gamma,ffgamma):
    tiles=[]
    for key in ("qkv","o","ff","down"):
        w,sc=params[key]
        cols=32*((len(w)+31)//32)
        rows=64*((w.shape[1]+63)//64)
        w=np.pad(w,((0,cols-len(w)),(0,rows-w.shape[1])))
        sc=np.pad(sc,(0,cols-len(sc)))
        for k in range(0,rows,64):
            for c in range(0,cols,32):
                tiles.append((w[c:c+32,k:k+64],sc[c:c+32]))
    assert len(tiles)==23
    with path.open("w") as f:
        for w,_ in tiles:
            for chip in range(8):
                k,c=16*(chip%4),16*(chip//4)
                for row in w[c:c+16,k:k+16].T:
                    print(pack(row,8),file=f)
        emit_words(f,np.stack([sc for _,sc in tiles]))
        emit_words(f,gamma)
        emit_words(f,ffgamma)
        emit_words(f,rope)
        emit_words(f,expo)
        emit_words(f,np.pad(sig,(0,3)))
    assert len(path.read_text().splitlines())==3449


def planes(stream,x,w):
    """Independently compute all signed partial dots before any reduction."""
    q=rnd(x*127,np.maximum(1,np.abs(x).max(1,keepdims=True)))
    q=np.pad(q,((0,0),(0,(-q.shape[1])%64)))
    w=np.pad(w,((0,(-w.shape[0])%32),(0,(-w.shape[1])%64)))
    for k in range(0,q.shape[1],64):
        for c in range(0,w.shape[0],32):
            dots=[]
            for src in range(8):
                i=k+16*(src%4)
                j=c+16*(src//4)
                dots.append(q[:,i:i+16] @ w[j:j+16,i:i+16].T)
            for row in range(16):
                for shift in (0,8,16):
                    print(" ".join(pack(t[row]>>shift,8) for t in dots),file=stream)


def pass_vectors(out,m,ids):
    with (out/"planes.hex").open("w") as stream:
        return trajectory(out,m,ids,stream)


def trajectory(out,m,ids,stream):
    (out/"tokens.hex").write_text("".join(f"{t:x}\n" for t in ids))
    with (out/"emb.hex").open("w") as f:
        emit_words(f,fixed(m["emb"]))
    x=fixed(m["emb"][ids])
    for l in range(5):
        params=dict(qkv=quant(torch.cat([m[k][l] for k in ("q","k","v")])),
                    o=quant(m["o"][l]),ff=quant(torch.cat([m[k][l] for k in ("gate","up")])),
                    down=quant(m["down"][l]))
        gamma=fixed(m["att"][l])
        ffgamma=fixed(m["ff"][l])
        program(out/f"layer{l}.hex",params,gamma,ffgamma)
        h=norm(x,gamma)
        qkv=linear(h,params["qkv"])
        rot=np.column_stack((rotate(qkv[:,:96]),qkv[:,96:]))
        att=attention(rot)
        skip=x+linear(att,params["o"])
        ff_in=norm(skip,ffgamma)
        full=linear(ff_in,params["ff"])
        gate,up=np.split(full,2,axis=1)
        idx=rnd(gate,128)+256
        s=np.where(idx<0,0,np.where(idx>512,65536,sig[idx.clip(0,512)]))
        act=rnd(rnd(gate*s,65536)*up,4096)
        x=skip+linear(act,params["down"])
        for values,op in ((h,"qkv"),(att,"o"),(ff_in,"ff"),(act,"down")):
            planes(stream,values,params[op][0])
        with (out/f"ref{l}.hex").open("w") as f:
            for stage,y in enumerate((h,qkv,rot,att,skip,ff_in,full,act,x),1):
                assert np.abs(y).max()<2**31
                print(stage,y.shape[1],file=f)
                for row in y:
                    print(" ".join(f"{int(v)&0xffffffff:08x}" for v in row),file=f)
    final=norm(x,fixed(m["norm"]))
    # Shared scale preserves logit order. This host calculation does
    # not consume any observed hardware activation or partial dot.
    weights=m["emb"].double().numpy()
    head=np.rint(127*weights/np.abs(weights).max()).astype(np.int64)
    peak=np.maximum(1,np.abs(final).max(1,keepdims=True))
    logits=rnd(127*final,peak) @ head.T
    planes(stream,final,head)
    with (out/"head.hex").open("w") as f:
        for block in range(16):
            for chip in range(8):
                k,c=16*(chip%4),block*32+16*(chip//4)
                for row in head[c:c+16,k:k+16].T:
                    print(pack(row,8),file=f)
    with (out/"last.hex").open("w") as f:
        emit_words(f,fixed(m["norm"]))
    with (out/"logits.hex").open("w") as f:
        print(10,64,file=f)
        for row in final:
            print(" ".join(f"{int(v)&0xffffffff:08x}" for v in row),file=f)
        for block in range(16):
            for row in logits:
                for j in range(8):
                    stop=block*32+(j+1)*4
                    print(pack(row[stop-4:stop],32),row[:stop].argmax(),file=f)
    teacher=prefill(m,ids)
    fp=teacher @ m["emb"].T
    approx=torch.from_numpy(final).float()/ONE @ m["emb"].T
    pred=torch.from_numpy(logits.astype(np.float64)*peak*np.abs(weights).max()/(ONE*127*127))
    report=dict(ids=ids,top=logits.argmax(1).tolist(),
                top_matches=int((pred.argmax(1)==fp.argmax(1)).sum()),
                logit_mae=float((pred-fp).abs().mean()),logit_max=float((pred-fp).abs().max()),fp=fp.argmax(1).tolist(),fixed_hidden=approx.argmax(1).tolist(),
                mean_abs=float((fp-approx).abs().mean()),max_abs=float((fp-approx).abs().max()))
    (out/"reference.json").write_text(json.dumps(report,indent=2)+"\n")
    return report


def generate(out):
    m,tok=read_assets(Path(os.environ["STORIES_MODEL"]))
    text="Once upon a time, there was a little girl named Lily. She lived with her family in a small house."
    ids=([tok.bos_id()]+tok.encode(text))[:15]+[0]
    first=pass_vectors(out,m,ids)
    (out/"next").mkdir()
    second=pass_vectors(out/"next",m,ids[:15]+[first["top"][14]])
    assert first["top"][:15]==second["top"][:15]
    print("CPU integer trajectory",first["top"][14],second["top"][15],flush=True)


if __name__=="__main__":
    generate(Path(sys.argv[1]))
