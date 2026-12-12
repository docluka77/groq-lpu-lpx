"""Replay batch ownership and compare all retired IDs with the integer oracle."""
import json
from pathlib import Path
import re
import sys


def require(ok, message):
    if not ok:
        raise ValueError(message)


def main(root):
    traces = {}
    for seed, width in enumerate([2, 4, 8, 16, 16, 1], 8930):
        path, = root.glob(f"*_batch_test_{seed}/sim.log")
        text = path.read_text()
        require(not re.search(r"^UVM_(FATAL|ERROR)\s+[^:]+.*\[", text, re.M), "simulation error")
        summary, = re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\] (.*)$", text, re.M)
        counts = {key: int(v) for key, v in re.findall(r"(\w+)=(\d+)", summary)}
        batches = 3 if seed == 8934 else 2
        n = width*2
        target = dict(requests=n, retired=n, checks=n*5524, tiles=batches*131,
                      transfers=n*3144, local_writes=(16*batches+n)*1048,
                      singles=batches if width==1 else 0, replay=0 if seed in (8930, 8935) else batches*1048, overlap=batches*2080)
        require(all(counts[k] == v for k, v in target.items()), f"traffic differs {seed}")
        observed = re.findall(r"^PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)$", text, re.M)
        require(len(observed)==n and counts["batches"]==batches, "missing delivery")
        masks = [0xaaaa, 0xdddd, 0x7777] if seed == 8934 else [(1<<width)-1]*2
        epochs = [0]*width
        prev = 0
        for mask in masks:
            for _ in range(bin(mask).count("1")):
                user, pos, token, cycle = map(int, observed.pop(0))
                require(mask & (1<<user) and pos==epochs[user] and cycle>prev, "stale or duplicate")
                mask ^= 1<<user
                # A reference record has 1 ID, 46 stage lines and 16 score blocks.
                lines = (root/f"ref{user}.hex").read_text().splitlines()
                require(token==int(lines[63*(pos+1)-1].split()[-1]), "prediction mismatch")
                prev = cycle
                epochs[user] += 1
        require(epochs == [2]*width and prev<counts["cycles"], "wrong drain")
        traces[seed] = counts
    (root/"pool.json").write_text(json.dumps(traces, indent=2)+"\n")
    print("POOL_AUDIT_OK", sum(c["retired"] for c in traces.values()))


if __name__ == "__main__":
    main(Path(sys.argv[1]))
