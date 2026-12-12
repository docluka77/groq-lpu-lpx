"""Reconstruct both outputs from real retirements and check interleaving."""
import json
import os
from pathlib import Path
import re
import sys

import sentencepiece as sp

def audit(build):
    tok=sp.SentencePieceProcessor(model_file=str(Path(os.environ["STORIES_MODEL"])/"tok512.model"))
    log,=build.glob("*_decode_test_8910/sim.log")
    rows=re.findall(r"^PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)$",log.read_text(),re.M)
    observed=[[],[]]
    prev=0
    lead=0
    for row in rows:
        user,pos,word,cycle=map(int,row)
        if cycle<=prev or pos!=len(observed[user]):
            raise ValueError("Missing or repeated retirement")
        prev=cycle
        observed[user].append(word)
        lead=max(lead,len(observed[0])-len(observed[1]))
    if lead<5:
        raise ValueError("No progress while peer paused")
    summary=[]
    for s,preds in enumerate(observed):
        ref=json.loads((build/f"report{s}.json").read_text())
        if len(preds)!=142 or preds[14:]!=ref["generated"]:
            raise ValueError("Incorrect 128-token trajectory")
        report=dict(user=s,text=tok.decode(ref["tokens"][:15]+preds[14:]),ids=preds[14:],
                    fp_top1=ref["fp_top1"],mae=ref["mae"],max_error=ref["max_error"])
        print(s,len(preds),report["fp_top1"],report["mae"],report["text"][:96])
        summary.append(report)
    (build/"observed.json").write_text(json.dumps(summary,indent=2)+"\n")


if __name__=="__main__":
    audit(Path(sys.argv[1]))
