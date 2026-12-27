"""Synthetic log mutations, independent of the archived RTL traces."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stories_decode_stream.audit_pair import trace


TOKENS = [list(range(142)), list(range(200, 342))]


def fixture():
    # Alternate until the pause. Then emit the delayed second user and
    # continue alternating, draining its remaining requests at the end.
    order = [0, 1] * 23 + [0] * 5 + [1, 0] * 114 + [1] * 5
    seen = [0, 0]
    lines = []
    for t, u in enumerate(order, 1):
        p = seen[u]
        lines.append(f'PREDICT user={u} pos={p} id={TOKENS[u][p]} cycle={t}')
        seen[u] += 1
    lines += ['UVM_INFO test [NEW_UVM_PASS] network=1 accepted=284 retired=284 kv=1420 '
              'checks=1568816 logits=145408 transfers=14286336 replays=297632 stalls=7 cycles=324',
              'UVM_ERROR : 0', 'UVM_FATAL : 0']
    return '\n'.join(lines)


class StreamTest(unittest.TestCase):
    def test_window(self):
        row = trace(fixture(), True, TOKENS)
        self.assertEqual(row['first_generated_cycles'], [29, 30])
        self.assertEqual(row['aligned_feedback_cycles'], 254)
        self.assertEqual(row['feedback_per_mcycle'], 1e6)

    def test_reject_tampering(self):
        text = fixture()
        for old, new in [('pos=0 id=0 ', 'pos=0 id=9 '), ('id=341 ', 'id=321 '),
                         ('user=0 pos=24', 'user=1 pos=23'), ('cycle=3\n', 'cycle=2\n'),
                         ('network=1', 'network=0'), ('transfers=14286336', 'transfers=0'),
                         ('replays=297632', 'replays=0'), ('cycles=324', 'cycles=323'),
                         ('PREDICT user=0 pos=0', 'MISSING'), ('FATAL : 0', 'FATAL : 1')]:
            with self.subTest(old=old), self.assertRaises(ValueError):
                trace(text.replace(old, new, 1), True, TOKENS)


if __name__ == '__main__':
    unittest.main()
