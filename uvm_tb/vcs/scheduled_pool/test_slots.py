"""In-memory schedule monitor controls, independent of the VCS build."""
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tail_pool.check import audit_slots


def rows(restarts):
    return ''.join(
        f'LIFETIME_RESULT chip={i} issued=4 retired=4 left=0000000\n'
        f'TAIL_RESULT chip={i} restarts={restarts} remaining=0\n'
        for i in range(8)) + 'PREDICT user=0 pos=0 id=7 cycle=55\n'


class Slots(unittest.TestCase):
    def check(self, text, tail=False, transfers=32, logs=1):
        root, log = Mock(), Mock()
        root.glob.return_value = [log] * logs
        log.read_text.return_value = text
        r = {'counts': {'transfers': transfers, 'retired': 1, 'batches': 1}}
        return audit_slots(root, 9, r, tail)

    def test_phases(self):
        a = self.check(rows(0))
        b = self.check(rows(130), True)
        self.assertEqual((a['tail_per_chip'], b['tail_per_chip']), (0, 130))
        self.assertEqual(a['predictions_sha256'], b['predictions_sha256'])

    def test_bad_records(self):
        for tail in (False, True):
            base = rows(130 if tail else 0)
            for key, value in [('chip=1', 'chip=0'), ('issued=4', 'issued=3'),
                               ('retired=4', 'retired=3'), ('left=0', 'left=1'),
                               ('remaining=0', 'remaining=1'), ('TAIL_RESULT', 'TAIL'),
                               ('PREDICT', 'LOST'), ('LIFETIME_RESULT', 'MISSING')]:
                with self.subTest(tail=tail, field=key), self.assertRaises(ValueError):
                    self.check(base.replace(key, value, 1), tail)
            for extra in ['TAIL_RESULT corrupt\n', 'LIFETIME_RESULT corrupt\n']:
                with self.subTest(tail=tail, extra=extra), self.assertRaises(ValueError):
                    self.check(base + extra, tail)
            with self.assertRaises(ValueError):
                self.check(rows(0 if tail else 130), tail)

    def test_accounting(self):
        for kwargs in [dict(transfers=0), dict(transfers=33), dict(logs=0), dict(logs=2)]:
            with self.subTest(**kwargs), self.assertRaises(ValueError):
                self.check(rows(0), **kwargs)


if __name__ == '__main__':
    unittest.main()
