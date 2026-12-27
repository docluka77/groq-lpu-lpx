"""Recheck two complete 8910 runs against the same packed fixed-point vectors."""
import argparse
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from turbo_pool.audit_vectors import IMAGE_SHA, PREDICT, digest, read_reference, require


def vectors(root):
    names = ['image.hex'] + [f'layer{i}.hex' for i in range(5)]
    names += [f'{prefix}{i}.{ext}' for prefix, ext in [('ref', 'hex'), ('report', 'json')]
              for i in range(2)]
    hashes = {name: digest((root / name).read_bytes()) for name in names}
    require(hashes['image.hex'] == IMAGE_SHA, 'unexpected Stories260K image')
    predicted, teacher = [], []
    for user in range(2):
        data = json.loads((root / f'report{user}.json').read_text())
        tokens = data['tokens']
        winners = read_reference((root / f'ref{user}.hex').read_text().splitlines(),
                                 tokens[:15], 142)
        require(len(tokens) == 143 and winners[14:] == tokens[15:] == data['generated'],
                'teacher prefix or integer trajectory differs')
        predicted.append(winners)
        teacher.append({k: data[k] for k in ('fp_top1', 'mae', 'max_error')})
    return hashes, predicted, teacher


def schedule():
    """Model grants at request boundaries with the deliberate second-user pause."""
    count = [0, 0]
    turn = 0
    while min(count) < 142:
        ready = [count[0] < 142, count[1] < 142 and not (count[1] == 23 and count[0] < 28)]
        user = turn if ready[turn] else 1 - turn
        yield user, count[user]
        count[user] += 1
        turn = 1 - user


def trace(text, network, predictions):
    lines = [s for s in text.splitlines() if s.startswith('PREDICT')]
    require(len(lines) == 284, 'incomplete or extra retirement')
    previous = 0
    cycles = [[], []]
    retired = []
    for line, (user, pos) in zip(lines, schedule(), strict=True):
        match = PREDICT.fullmatch(line)
        require(match, 'invalid prediction')
        slot, index, token, cycle = map(int, match.groups())
        require((slot, index, token) == (user, pos, predictions[user][pos]),
                f'wrong grant, position or token at user {user} position {pos}')
        require(cycle > previous, 'retirement cycle')
        previous = cycle
        cycles[user].append(cycle)
        retired.append([slot, index, token])
    require(all(c[15] > max(x[14] for x in cycles) for c in cycles), 'overlapping prompt')
    for key in ('ERROR', 'FATAL'):
        require(re.findall(r'^UVM_' + key + r'\s*:\s*(\d+)\s*$', text, re.M) == ['0'],
                f'UVM {key} summary')
    fields = dict(network=int(network), accepted=284, retired=284, kv=284 * 5,
                  checks=284 * 5524, logits=284 * 512, transfers=284 * 131 * 48 * 8 * network,
                  replays=284 * 131 * 8 * network)
    expected = ' '.join(f'{k}={v}' for k, v in fields.items())
    summary, = re.findall(r'^UVM_INFO [^\n]*\[NEW_UVM_PASS\] (.*)$', text, re.M)
    match = re.fullmatch(re.escape(expected) + r' stalls=(\d+) cycles=(\d+)', summary)
    require(match and int(match[1]) > 0 and int(match[2]) == previous + 40, 'counter or drain')
    # The first prediction comes from the last prompt position, not a feedback input.
    window = previous - max(c[14] for c in cycles)
    return dict(**fields, stalls=int(match[1]), cycles=int(match[2]),
                first_generated_cycles=[c[14] for c in cycles],
                last_generated_cycles=[c[-1] for c in cycles],
                aligned_feedback_cycles=window, feedback_tokens=254,
                feedback_per_mcycle=254e6 / window,
                ordered_predictions_sha256=digest(json.dumps(retired).encode()))


def audit(resident, network):
    hashes, predictions, teacher = vectors(resident)
    require((hashes, predictions, teacher) == vectors(network), 'different fixtures')
    result = dict(seed=8910, inputs_sha256=hashes, teacher_on_integer_prefixes=teacher)
    for key, root in [('resident', resident), ('network', network)]:
        path, = root.glob('*_decode_test_8910/sim.log')
        data = path.read_bytes()
        row = trace(data.decode(), key == 'network', predictions)
        observed = json.loads((root / 'observed.json').read_text())
        require(len(observed) == 2 and all(o['user'] == i and o['ids'] == predictions[i][14:]
                for i, o in enumerate(observed)), 'postcheck trajectory')
        result[key] = dict(log_sha256=digest(data), **row)
    require(result['resident']['ordered_predictions_sha256'] ==
            result['network']['ordered_predictions_sha256'], 'different predictions')
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('resident', type=Path)
    parser.add_argument('network', type=Path)
    args = parser.parse_args()
    print(json.dumps(audit(args.resident, args.network), indent=2))
