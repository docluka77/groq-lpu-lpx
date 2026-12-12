"""Drive repeated greedy decode with the sampled RTL IDs in one VCS process."""
import argparse
import errno
import json
import os
from pathlib import Path
import re
import subprocess
import time

from vectors import emit, prefill, read_assets, torch


PROMPTS = [
    "Once upon a time", "One day, a little fox", "The sun was shining",
    "Lily and her brother", "There was a red ball", "The cat looked up",
    "She loved to play", "A little boy went to the park", "The dog ran",
    "Tom was very happy", "In a big house", "It was a rainy day",
    "The little girl smiled", "He wanted to find", "One morning, the bird",
    "The moon was bright",
]


def prepare(model, history, directory):
    directory.mkdir()
    hidden = torch.stack([prefill(model,seq)[-1] for seq in history])
    return emit(directory,model,hidden,history)


def wait_retire(proc, path, deadline):
    while time.monotonic()<deadline:
        if path.is_file():
            rows = path.read_text().splitlines()
            if rows and rows[-1]=="END":
                tokens = list(map(int,rows[:-1]))
                if len(tokens)!=16 or any(not 0<=t<512 for t in tokens):
                    raise RuntimeError("invalid RTL token batch")
                return tokens
        if proc.poll() is not None:
            raise RuntimeError("simulation exited before batch retirement")
        time.sleep(0.5)
    raise TimeoutError("missing RTL token batch")


def release(proc, pipe, seq, deadline):
    while time.monotonic()<deadline and proc.poll() is None:
        try:
            fd = os.open(pipe, os.O_WRONLY | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno != errno.ENXIO:
                raise
            time.sleep(0.25)
            continue
        with os.fdopen(fd,"w") as f:
            print(seq,file=f)
        return
    raise TimeoutError("no simulator waiting for next batch")


def run(build, out, rounds):
    binary=(build/"simv").resolve(strict=True)
    out=out.resolve()
    out.mkdir(parents=True,exist_ok=False)
    model,tok=read_assets(Path(os.environ["STORIES_MODEL"]))
    histories=[[tok.bos_id()]+tok.encode(p) for p in PROMPTS]
    teacher=prepare(model,histories,out/"0")
    pipe=out/"continue"
    os.mkfifo(pipe,0o600)
    cmd=[str(binary),"+UVM_TESTNAME=head_test","+ntb_random_seed=8893","+UVM_VERBOSITY=UVM_LOW",
         f"+ROUNDS={rounds}",f"+HEAD={out}/0/head.hex",f"+FEEDBACK={out}"]
    ledger=[]
    with (out/"sim.log").open("w") as log:
        proc=subprocess.Popen(cmd,cwd=out,stdout=log,stderr=subprocess.STDOUT)
        print("VCS",proc.pid,flush=True)
        try:
            for i in range(rounds):
                sampled=wait_retire(proc,out/f"retired{i}.txt",time.monotonic()+300)
                if sampled!=teacher["int_top"]:
                    raise RuntimeError("RTL feedback differs from the integer oracle")
                ledger.append(dict(batch=i,tokens=sampled,fp_matches=teacher["top_matches"],
                                   mean_abs=teacher["mean_abs"],max_abs=teacher["max_abs"]))
                print("retired",ledger[-1],flush=True)
                # Always extend the input with actual RTL output, including
                # any disagreement with the unquantized FP32 teacher.
                for seq,token in zip(histories,sampled):
                    seq.append(token)
                if i+1<rounds:
                    teacher=prepare(model,histories,out/str(i+1))
                    release(proc,pipe,i+1,time.monotonic()+30)
            if proc.wait(timeout=90)!=0:
                raise RuntimeError("simulation failed")
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
    text=(out/"sim.log").read_text(errors="replace")
    if any(re.findall(r"^UVM_"+kind+r"\s*:\s*(\d+)",text,re.M)!=["0"] for kind in ("ERROR","FATAL")):
        raise RuntimeError("unclean UVM summary")
    observed=re.findall(r"^HEAD_TOKEN batch=(\d+) row=(\d+) next=(\d+)$",text,re.M)
    expected=[(i,r,item["tokens"][r]) for i,item in enumerate(ledger) for r in range(16)]
    if [tuple(map(int,t)) for t in observed]!=expected:
        raise RuntimeError("feedback file disagrees with retirement log")
    stats=re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\] positions=(\d+) logits=(\d+) transfers=(\d+) "
                     r"replays=(\d+) stalled=(\d+) cycles=(\d+)$",text,re.M)
    if len(stats)!=1 or list(map(int,stats[0][:4]))!=[rounds*n for n in (16,8192,6144,512)]:
        raise RuntimeError("incomplete multi-batch retirement")
    report=dict(streams=16,rounds=rounds,cycles=int(stats[0][-1]),stalled=int(stats[0][-2]),
                fp_matches=sum(r["fp_matches"] for r in ledger),tokens=16*rounds,ledger=ledger,
                decoded=[tok.decode(seq[1:]) for seq in histories])
    (out/"feedback.json").write_text(json.dumps(report,indent=2)+"\n")
    print("FEEDBACK_PASS",report["tokens"],report["cycles"],report["fp_matches"])


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build",type=Path)
    parser.add_argument("out",type=Path)
    parser.add_argument("--rounds",type=int,choices=range(2,9),default=4)
    args=parser.parse_args()
    run(args.build,args.out,args.rounds)
