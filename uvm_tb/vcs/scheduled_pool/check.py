"""Rebuild each rolling schedule and check all eight reservation monitors."""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from decode_rolling.check import run
from tail_pool.check import audit_slots


def check(root):
    results = []
    for seed in (8951, 8941, 8952):
        row = run(root, seed)
        results.append(audit_slots(root, seed, row, tail=False))
    (root / 'checked.json').write_text(json.dumps(results, indent=2) + '\n')
    print('SCHEDULE_OK', sum(r['counts']['transfers'] for r in results))


if __name__ == '__main__':
    check(Path(sys.argv[1]))
