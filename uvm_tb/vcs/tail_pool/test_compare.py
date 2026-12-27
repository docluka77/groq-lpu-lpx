"""Adversarial cases for comparison after user replacement."""
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tail_pool.compare import compare, trace


FIRST = 'PREDICT user=0 pos=0 id=12 cycle=1\n'
OTHER = 'PREDICT user=1 pos=0 id=15 cycle=2\n'
SWAP = 'REPLACE user=0 ref=7 cycle=1\n'
SECOND = 'PREDICT user=0 pos=0 id=34 cycle=3\n'
LEFT = FIRST + SWAP + OTHER + SECOND


class TestCompare(unittest.TestCase):
    def test_independent_slot_can_move(self):
        right = FIRST + SWAP + SECOND + OTHER.replace('cycle=2', 'cycle=4')
        row = compare(LEFT, right)
        self.assertEqual((row['predictions'], row['differing_retirement_positions']), (3, 2))
        self.assertEqual(row['aligned_predictions_sha256'],
                         compare(LEFT, LEFT)['aligned_predictions_sha256'])

    def test_same_triples_wrong_lifetime(self):
        # Swapping the two position-zero tokens preserves the bag of (slot,pos,id).
        right = FIRST.replace('id=12', 'id=34') + SWAP + OTHER + SECOND.replace('id=34', 'id=12')
        with self.assertRaisesRegex(ValueError, 'different slot'):
            compare(LEFT, right)

    def test_wrong_reference_even_with_same_tokens(self):
        with self.assertRaisesRegex(ValueError, 'different slot'):
            compare(LEFT, LEFT.replace('ref=7', 'ref=8'))

    def test_broken_histories(self):
        for bad in ('', SWAP, FIRST + SWAP, FIRST + SECOND, FIRST + FIRST,
                    FIRST + SWAP + SWAP + SECOND, LEFT.replace('ref=7', 'ref=16'),
                    FIRST + OTHER + SWAP + SECOND, LEFT.replace('cycle=3', 'cycle=2'),
                    LEFT.replace('user=1', 'user=16'), LEFT.replace('pos=0', 'pos=2'),
                    FIRST + SWAP.replace('cycle=1', 'cycle=2') + SECOND,
                    LEFT + 'PREDICT corrupt\n', LEFT + 'REPLACE corrupt\n'):
            with self.subTest(text=bad), self.assertRaises(ValueError):
                trace(bad)


if __name__ == '__main__':
    unittest.main()
