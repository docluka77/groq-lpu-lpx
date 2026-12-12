"""Separate activation and weight quantization at fixed, RTL-driven histories."""
import argparse
import json
import os
from pathlib import Path

from vectors import torch, prefill, read_assets
from feedback import PROMPTS


def analyze(out):
    model,tok=read_assets(Path(os.environ["STORIES_MODEL"]))
    result=json.loads((out/"feedback.json").read_text())
    w=model["emb"]
    dw=w.abs().max()/127
    qw=(w/dw).round()
    histories=[[tok.bos_id()]+tok.encode(p) for p in PROMPTS]
    counts={name:0 for name in ("input_only","weight_only","both")}
    different=[]
    total=0
    error=0.0
    peak=0.0
    if len(result["ledger"])!=result["rounds"]:
        raise ValueError("truncated feedback history")
    for i,batch in enumerate(result["ledger"]):
        ref=json.loads((out/str(i)/"teacher.json").read_text())
        if ref["tokens"]!=histories or batch["batch"]!=i or len(batch["tokens"])!=16:
            raise ValueError("input prefix does not extend prior hardware retirement")
        y=torch.stack([prefill(model,p)[-1] for p in histories])
        dx=y.abs().amax(1,keepdim=True)/127
        qx=(y/dx).round()
        fp=y @ w.T
        # Double precision is exact for all integer products and their sums here.
        raw=qx.double() @ qw.double().T
        views=dict(input_only=(qx*dx) @ w.T, weight_only=y @ (qw*dw).T,
                   both=raw.float()*dx*dw)
        if raw.argmax(1).tolist()!=batch["tokens"] or fp.argmax(1).tolist()!=ref["fp_top"]:
            raise ValueError("retirement or teacher changed")
        error+=(views["both"]-fp).abs().double().sum().item()
        peak=max(peak,(views["both"]-fp).abs().max().item())
        ids={k:v.argmax(1).tolist() for k,v in views.items()}
        for r,(a,b) in enumerate(zip(ref["fp_top"],batch["tokens"])):
            for name in counts:
                counts[name]+=int(ids[name][r]!=a)
            if a!=b:
                different.append(dict(batch=i,stream=r,fp=a,rtl=b,
                                      input_only=ids["input_only"][r],weight_only=ids["weight_only"][r],
                                      fp_gap=float(fp[r,a]-fp[r,b]),int_gap=int(raw[r,b]-raw[r,a])))
            histories[r].append(b)
            total+=1
    if total!=result["tokens"] or total-len(different)!=result["fp_matches"]:
        raise ValueError("feedback total mismatch")
    report=dict(tokens=total,logits=512*total,top1_mismatches=counts,
                mean_abs=error/(512*total),max_abs=peak,different=different)
    print(json.dumps(report,indent=2))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out",type=Path)
    analyze(parser.parse_args().out)
