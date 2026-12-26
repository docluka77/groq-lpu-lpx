#!/usr/bin/env python3
"""Cross-check turbo_pool reference files against pinned prompts and retired tokens."""

import argparse
import csv
import hashlib
import json
import re
import shlex
import struct
from pathlib import Path

HERE = Path(__file__).resolve().parent
VALID_SHA = "94e431816c4cce81ff71e4408ff8d3bda9a42e8d2663986697c3954288cb38b4"
# Each row hashes 15 little-endian signed 32-bit IDs including BOS.
# Hash the ordered concatenation of binary row digests, including duplicates.
PROMPTS = {
    16: "a5523dff2653f9bce662ed3e4c762083d9fe4368e132c76b2857e5285dab7fa1",
    64: "d21e063d458517381ced46ad02503f2b9740aa65deb8762f9245fa61d6123c49",
}
IMAGE_SHA = "1df421755ddd20cdf22944e0a01f7a387a656b49d5a41e370d4f1677eabcab0f"
REFERENCE_SHA = {
    16: "0130e7e13110163beb404f2236780333d069523db9636acf70a868dbaccd9797",
    64: "d600801b758c1878bbf812ecc063dccf893b13825883076ecb14fdc24b4cbb79",
}
WIDTHS = (64, 128, 128, 64, 64, 64, 344, 172, 64) * 5 + (64,)
STAGE = {w: re.compile(rf"[0-9a-fA-F]{{1,8}}(?: [0-9a-fA-F]{{1,8}}){{{w-1}}}") for w in set(WIDTHS)}
LOGITS = re.compile(r"([0-9a-fA-F]{256}) ([0-9]+)")
PREDICT = re.compile(r"PREDICT user=(\d+) pos=(\d+) id=(\d+) cycle=(\d+)")
REPLACE = re.compile(r"REPLACE user=(\d+) ref=(\d+) cycle=(\d+)")


def require(ok, detail):
    if not ok:
        raise ValueError(detail)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_reference(lines, prompt, steps):
    """Check stimulus, stage dimensions, signed running argmax and feedback."""
    require(len(prompt) == 15 and all(0 <= token < 512 for token in prompt) and steps > 0, "invalid prompt length or step count")
    lines = iter(lines)
    winners = []
    for p in range(steps):
        expected = prompt[p] if p < 15 else winners[-1]
        require(next(lines, "").strip() == str(expected), f"input token at position {p}")
        for i, width in enumerate(WIDTHS):
            row = next(lines, "").strip()
            require(STAGE[width].fullmatch(row), f"stage {i} data or width at position {p}")
        best, winner = -(1 << 31), 0
        for blk in range(16):
            match = LOGITS.fullmatch(next(lines, "").strip())
            require(match, f"packed logits at position {p} block {blk}")
            # The leftmost word is lane 31. Preserve the earliest global tie.
            scores = struct.unpack(">32i", bytes.fromhex(match[1]))[::-1]
            for lane, value in enumerate(scores):
                if value > best:
                    best, winner = value, 32 * blk + lane
            require(winner == int(match[2]), f"argmax at position {p} block {blk}")
        winners.append(winner)
    require(next(lines, None) is None, "trailing reference rows")
    return winners


def check_events(lines, predictions, users, steps, swap):
    """Replay the two clean manifest schedules, including context replacement."""
    require(0 < users <= len(predictions) and steps > 0, "invalid case dimensions")
    quota = [steps - (u % 4 if swap else 0) for u in range(users)]
    owner = list(range(users))
    used = [0] * users
    pos = [0] * users
    pending = None
    feedback = replacements = 0
    last_cycle = -1
    for raw in lines:
        line = raw.strip()
        if pending is not None:
            event = REPLACE.fullmatch(line)
            require(event and tuple(map(int, event.groups())) == pending, f"expected replacement {pending}")
            u, new_owner, _ = pending
            owner[u] = new_owner
            pos[u] = 0
            replacements += 1
            pending = None
            continue
        event = PREDICT.fullmatch(line)
        require(event, f"unexpected event {line!r}")
        u, p, token, cycle = map(int, event.groups())
        require(cycle > last_cycle, f"duplicate or reordered retirement at cycle {cycle}")
        last_cycle = cycle
        require(u < users and used[u] < quota[u] and p == pos[u], f"bad context u={u} pos={p}")
        seq = predictions[owner[u]]
        require(p < len(seq) and token == seq[p], f"wrong prediction u={u} ref={owner[u]} pos={p}")
        used[u] += 1
        pos[u] += 1
        feedback += int(p >= 15)
        if swap and used[u] == 1 + u % 3:
            pending = (u, (u + 7) % users, cycle)
    require(pending is None and used == quota and replacements == (users if swap else 0),
            "missing retirement or replacement")
    return dict(retired=sum(used), feedback=feedback, replacements=replacements)


def check_prompts(assets, users):
    # Use the existing checkpoint/tokenizer validation. Independently pin the
    # actual token streams and membership in the unmodified validation corpus.
    from prepare import load_prompts, read_assets

    _, tokenizer = read_assets(assets)
    texts = load_prompts(assets, users)
    require(len(texts) == users, "missing prompts")
    if users == 64:
        corpus = (assets / "TinyStories-valid.txt").read_bytes()
        require(digest(corpus) == VALID_SHA, "wrong TinyStories validation file")
        records = corpus.decode("utf-8").split("<|endoftext|>")[:-1]
        prefixes = {" ".join(x.strip() for x in doc.splitlines() if x.strip())[:160] for doc in records}
        require(all(s in prefixes for s in texts[16:]), "missing validation excerpt")
    bos = tokenizer.bos_id()
    ids = [([bos] + tokenizer.encode(s) + [bos] * 15)[:15] for s in texts]
    rows = [hashlib.sha256(struct.pack("<15i", *v)).digest() for v in ids]
    fingerprint = digest(b"".join(rows))
    require(fingerprint == PROMPTS[users], "prompt order or tokens changed")
    return ids, dict(built_in=16, excerpts=users-16, unique_texts=len(set(texts)),
                     unique_token_rows=len(set(rows)), token_sha256=fingerprint)


def check_launch(lines, root, test, seed, options):
    """Accept the standard uninstrumented run.py launch and one clean summary."""
    expected = [str(root / "simv"), "+UVM_TESTNAME=" + test, "+ntb_random_seed=" + seed,
                "+UVM_VERBOSITY=UVM_LOW"] + [s.replace("{work}", str(root)) for s in shlex.split(options)]
    require(lines and shlex.split(lines[0]) == expected, f"{seed}: unexpected simulator command")
    error = re.compile(r"^(?:Error[-:]|Fatal[-:]|Assertion .*?\bfailed\b|UVM_(?:ERROR|FATAL)\s+[^:\s])", re.I)
    require(not any(error.match(s) for s in lines), f"{seed}: simulator diagnostic")
    for level in ("ERROR", "FATAL"):
        counts = [m[1] for line in lines if (m := re.fullmatch(rf"UVM_{level}\s*:\s*(\d+)\s*", line))]
        require(counts == ["0"], f"{seed}: UVM_{level}")
    summaries = [s.split("[NEW_UVM_PASS] ", 1)[1] for s in lines
                 if s.startswith("UVM_INFO ") and "[NEW_UVM_PASS] " in s]
    require(len(summaries) == 1, f"{seed}: missing or duplicate summary")
    totals = {}
    for item in summaries[0].split():
        k, sep, v = item.partition("=")
        require(k and sep and v.isdecimal() and k not in totals, f"bad summary field {item!r}")
        totals[k] = int(v)
    return totals


def check_batches(lines, users):
    """Each batch consumes the queued admissions, then retires one user at a time."""
    queued = active = batches = singles = 0
    last = -1
    for line in lines:
        if line.startswith(("ADMIT", "BATCH")):
            event = re.fullmatch(r"(ADMIT|BATCH) mask=([0-9a-fA-F]{16}) cycle=(\d+)", line)
            require(event, f"malformed mask {line}")
            mask, cycle = int(event[2], 16), int(event[3])
            require(cycle >= last and 0 < mask < (1 << users), f"bad schedule {line}")
            if event[1] == "ADMIT":
                require(not ((queued | active) & mask), f"duplicate admission {line}")
                queued |= mask
            else:
                require(mask == queued and not active, f"unexpected batch {line}")
                active, queued = queued, 0
                batches += 1
                singles += int(mask.bit_count() == 1)
            last = cycle
        elif line.startswith("PREDICT"):
            event = PREDICT.fullmatch(line)
            require(event and int(event[1]) < users and int(event[4]) >= last, f"bad retirement {line}")
            bit = 1 << int(event[1])
            require(active & bit, f"retirement without active request {line}")
            active ^= bit
            last = int(event[4])
    require(not (queued | active), "requests remain at end of trace")
    return dict(batches=batches, singles=singles)


def check_trace(path, predictions, users, steps, swap, test, seed, options):
    data = path.read_bytes()
    lines = data.decode("utf-8", errors="replace").splitlines()
    totals = check_launch(lines, path.parent.parent, test, seed, options)
    schedule = check_batches(lines, users)
    events = (line for line in lines if line.startswith(("PREDICT", "REPLACE")))
    counts = check_events(events, predictions, users, steps, swap)
    n = counts["retired"]
    expected = dict(**schedule, N=len(predictions), users=users, requests=n, retired=n,
                    replacements=counts["replacements"], checks=n*sum(WIDTHS),
                    transfers=n*3144, replay=0, mxm_execs=n*131, act_fills=n*31)
    for key, value in expected.items():
        require(totals.get(key) == value, f"{path}: wrong {key}")
    return dict(**counts, users=users, stage_values=totals["checks"], implied_logits=n*512,
                cycles=totals["cycles"], **schedule,
                step_limit=steps, sim_sha256=digest(data))


def audit(root, assets, vectors_only=False, seed_only=None):
    root = root.resolve(strict=True)
    profile = root.name
    require(profile in ("turbo_pool", "turbo_pool64"), "choose the suite build directory")
    users, steps = (16, 32) if profile == "turbo_pool" else (64, 20)
    require(digest((root / "image.hex").read_bytes()) == IMAGE_SHA, "unexpected program image")
    ids, provenance = check_prompts(assets, users)
    paths = [root / f"ref{u}.hex" for u in range(users)]
    require(set(root.glob("ref*.hex")) == set(paths), "wrong set of reference files")
    predictions = []
    hashes = []
    for path, tokens in zip(paths, ids):
        data = path.read_bytes()
        hashes.append(hashlib.sha256(data).digest())
        try:
            predictions.append(read_reference(data.decode("ascii").splitlines(), tokens, steps))
        except ValueError as e:
            raise ValueError(f"{path}: {e}") from e
    require(digest(b"".join(hashes)) == REFERENCE_SHA[users], "reference digest mismatch")
    report = dict(suite=profile, image_sha256=IMAGE_SHA, prompts=provenance, vector_steps=users*steps,
                  reference_sha256=digest(b"".join(hashes)))
    if vectors_only:
        return dict(report, scope="vectors only")
    with (HERE.parent / profile / "tests.tsv").open() as f:
        manifest = [r for r in csv.reader(f, delimiter="\t") if r and not r[0].startswith("#")]
    with (root.parent / "results.tsv").open() as f:
        results = [r for r in csv.DictReader(f, delimiter="\t") if r["suite"] == profile]
    require(0 < len(results) <= len(manifest), "missing or extra results")
    if seed_only is None:
        require(len(results) == len(manifest), "incomplete results")
    cases = {}
    for i, ((test, seed, options), result) in enumerate(zip(manifest, results), 1):
        path = root / f"{i:02d}_{test}_{seed}" / "sim.log"
        require(all(result[k] == v for k, v in dict(suite=profile, test=test, seed=seed, verdict="PASS").items())
                and Path(result["log"]).resolve() == path.resolve(), f"wrong result row for seed {seed}")
        if seed_only is not None and seed_only != seed:
            continue
        flags = options.split()
        swap = "+SWAP" in flags
        require("+CLEAN" in flags and swap == ("+VARIABLE" in flags), "unsupported launch flags")
        config = dict(v.split("=", 1) for v in flags if "=" in v)
        active = int(config["+USERS"])
        counts = check_trace(path, predictions, active, int(config["+STEPS"]), swap, test, seed, options)
        cases[seed] = dict(**counts, unique_initial_prompt_rows=len(set(map(tuple, ids[:active]))))
    require(cases, "no completed case for that seed")
    scope = "vectors and retired predictions" if seed_only is None else "one case only"
    return dict(report, scope=scope, cases=cases)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("suite_directory", type=Path)
    p.add_argument("assets", type=Path)
    scope = p.add_mutually_exclusive_group()
    scope.add_argument("--vectors-only", action="store_true", help="Check reference inputs without simulation claims")
    scope.add_argument("--seed", help="Verify a single completed case and label partial coverage")
    args = p.parse_args()
    print(json.dumps(audit(args.suite_directory, args.assets, args.vectors_only, args.seed), indent=2))
