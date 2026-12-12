"""Cross-check the four batch traces against a completed resident decode
and the four-request baseline on the original network.
Arguments are the decode_batch build directory and two reference sim.log files.
"""
import json
import re
import sys
from pathlib import Path


def read(path, expected):
    s = path.read_text()
    rows = re.findall(r"^PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)$", s, re.M)
    summaries = re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\] (.*)$", s, re.M)
    if len(summaries) != 1 or len(rows) != expected or re.search(r"^UVM_(ERROR|FATAL) .*\[", s, re.M):
        raise ValueError(f"incomplete or unsuccessful simulation {path}")
    stats = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", summaries[0])}
    seq = [[], []]
    prev = 0
    for owner, pos, token, cycle in rows:
        stream = seq[int(owner)]
        if int(pos) != len(stream) or int(cycle) <= prev:
            raise ValueError(f"duplicate or out-of-order retirement {path}")
        stream.append(int(token))
        prev = int(cycle)
    if min(map(len, seq)) * 2 != expected or stats["retired"] != expected:
        raise ValueError("unbalanced user streams")
    return stats, seq


def main(build, resident, network):
    _, ref = read(resident, 284)
    stats, base = read(network, 4)
    if base != [x[:2] for x in ref] or stats["transfers"] != 201216:
        raise ValueError("baseline differs")
    out = {"original": stats}
    for seed, n, single in [(8923, 4, 0), (8920, 4, 4), (8921, 4, 0), (8922, 36, 4)]:
        path, = build.glob(f"*_batch_test_{seed}/sim.log")
        st, seq = read(path, n)
        batches = (n + single) // 2
        expect = dict(requests=n, batches=batches, singles=single, tiles=batches*131,
                      checks=n*5524, transfers=n*3144, replay=0 if seed == 8923 else batches*1048,
                      local_writes=(batches*16+n)*1048)
        if seq != [x[:n//2] for x in ref] or any(st[k] != v for k, v in expect.items()):
            raise ValueError(f"prediction or traffic mismatch {seed}")
        out[str(seed)] = st
    if not out["8921"]["cycles"] < out["8920"]["cycles"] < stats["cycles"]:
        raise ValueError("no improvement on the four-request run")
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main(*map(Path, sys.argv[1:]))
