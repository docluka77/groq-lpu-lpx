"""Compare tail preload against validated no-preload logs by slot lifetime."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from decode_steady.check import FORMATS, audit, require
from decode_rolling.check import run
from tail_pool.check import audit_slots


def trace(text):
    """Preserve global retirement order, but give each slot refill a new key."""
    reference = list(range(16))
    generation = [0] * 16
    next_pos = [0] * 16
    order = []
    last_cycle = -1
    for line in text.splitlines():
        op = line.partition(' ')[0]
        if op not in ('PREDICT', 'REPLACE'):
            continue
        match = re.fullmatch(FORMATS[op], line)
        require(match, f'invalid retirement event: {line}')
        slot, *args, cycle = map(int, match.groups())
        require(slot < 16, 'invalid slot')
        if op == 'PREDICT':
            pos, token = args
            require(pos == next_pos[slot] and cycle > last_cycle, 'position or cycle')
            order.append((slot, generation[slot], reference[slot], pos, token))
            last_cycle = cycle
            next_pos[slot] += 1
        else:
            ref, = args
            require(order and order[-1][0] == slot and next_pos[slot] and
                    ref < 16 and cycle == last_cycle, 'unpaired replacement')
            reference[slot] = ref
            generation[slot] += 1
            next_pos[slot] = 0
    require(order and all(not g or n for g, n in zip(generation, next_pos)),
            'empty trace or unfinished replacement')
    return order


def compare(left, right):
    a, b = trace(left), trace(right)
    aligned = sorted(a)
    require(aligned == sorted(b), 'different slot lifetimes or predictions')
    digest = sha256(json.dumps(aligned, separators=(',', ':')).encode()).hexdigest()
    return dict(predictions=len(a), aligned_predictions_sha256=digest,
                differing_retirement_positions=sum(x != y for x, y in zip(a, b)))


def inputs(root):
    names = ['image'] + [f'layer{i}' for i in range(5)] + [f'ref{i}' for i in range(16)]
    return {s + '.hex': sha256((root / (s + '.hex')).read_bytes()).hexdigest() for s in names}


def checked(root, seed, tail):
    log, = root.glob(f'*_batch_test_{seed}/sim.log')
    row = (run(root, seed) if seed in (8951, 8952) else
           audit(root, seed, 1, 32, replay=seed == 8961))
    audit_slots(root, seed, row, tail)
    row['log_sha256'] = sha256(log.read_bytes()).hexdigest()
    return row, log.read_text()


def replay(base, scheduled, tail):
    hashes = inputs(tail)
    require(inputs(base) == hashes == inputs(scheduled), 'different workload inputs')
    cases = []
    for seed in (8960, 8961, 8951, 8952):
        # Seed 8961 exercises stalls. It has no matched timing control.
        single = seed in (8960, 8961)
        ref, a = checked(base if single else scheduled, 8960 if single else seed, False)
        candidate, b = checked(tail, seed, True)
        cases.append(dict(reference=ref, tail=candidate, comparison=compare(a, b)))
    return dict(common_inputs_sha256=hashes,
                alignment=['slot', 'generation', 'reference', 'position', 'token'],
                cases=cases)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('base_pool', 'scheduled_pool', 'tail_pool'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    print(json.dumps(replay(args.base_pool, args.scheduled_pool, args.tail_pool), indent=2))
