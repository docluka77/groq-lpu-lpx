"""Check the observed greedy trajectory and causal prefix across invocations."""
import json
import os
from pathlib import Path
import re
import sys

import sentencepiece as sp


def audit(build):
    first, second = [json.loads((p / "reference.json").read_text())
                     for p in (build, build / "next")]
    case, = build.glob("*_layer_test_8901")
    log = (case / "sim.log").read_text()
    matches = re.findall(r"^SAMPLED pass=(\d+) pos=(\d+) next=(\d+)$", log, re.M)
    observed = [(int(p), int(i), int(t)) for p, i, t in matches]
    expected = [(p, i, t) for p, ref in enumerate((first, second))
                for i, t in enumerate(ref["top"])]
    if observed != expected or "[NEW_UVM_PASS]" not in log:
        raise ValueError("Missing, reordered or incorrect predictions")
    ids = first["ids"][:15]
    generated = [observed[14][2], observed[31][2]]
    if not generated[0] or second["ids"] != ids + generated[:1]:
        raise ValueError("Second pass did not use the observed winner")
    rows = [line.split() for line in (case / "retired.txt").read_text().splitlines()]
    order = [(l, i, c) for l in range(5) for i in range(16) for c in range(16)]
    if [tuple(map(int, row[:3])) for row in rows] != order * 2:
        raise ValueError("Missing, duplicate or reordered layer outputs")
    n = len(order)
    for offset, (layer, pos, chunk) in enumerate(order):
        if pos < 15 and rows[offset][3] != rows[n+offset][3]:
            raise ValueError(f"Future token affected layer {layer}, row {pos}, word {chunk}")
    if all(rows[i][3] == rows[n+i][3] for i in range(n) if order[i][1] == 15):
        raise ValueError("No change after append")
    tokenizer = sp.SentencePieceProcessor(model_file=str(Path(os.environ["STORIES_MODEL"]) / "tok512.model"))
    # The final window contains all 16 unique causal positions.
    report = dict(generated=generated, prompt=tokenizer.decode(ids),
                  text=tokenizer.decode(ids + generated),
                  unique_positions=16, prefix_words=5*15*16,
                  integer_winners=len(observed), fp32_top1=second["top_matches"],
                  fp32_mae=second["logit_mae"], fp32_max=second["logit_max"])
    (build / "trajectory.json").write_text(json.dumps(report, indent=2) + "\n")
    print("TRAJECTORY", json.dumps(report), flush=True)


if __name__ == "__main__":
    audit(Path(sys.argv[1]))
