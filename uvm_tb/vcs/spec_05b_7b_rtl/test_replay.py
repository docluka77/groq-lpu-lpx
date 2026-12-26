#!/usr/bin/env python3
"""Standalone boundary tests and negative controls for check_replay.py."""

from __future__ import annotations

import unittest

if __package__:
    from . import check_replay as replay
else:
    import check_replay as replay


# A manually packed tree with distinct bytes, including the root and bonus.
def tree(p, u):
    return replay.Vector(
        (0, 0, 0, 1, 1, 2, 3, 4), bytes([255] + [128] * 7),
        bytes([255] + p), bytes([0] + u), bytes(range(0x10, 0x18)), 0x99,
    )


class TreeTests(unittest.TestCase):
    def test_archived_example(self):
        row = ("T 8d1200 81c80f0d8105adff a2d4190366018bff 5dfdda49ef0b7d00 "
               "3b71e127a00817c4 24")
        got = replay.predict(replay.parse_vector(row))
        self.assertEqual(got, (0x27, 5, 3, 4, 3, 0x0024e108c4))

    def test_inclusive_integer_threshold(self):
        # q=128, p=1: u=2 is exactly the acceptance threshold.
        for p, u, accept in [(0, 0, True), (0, 1, False), (1, 1, True),
                             (1, 2, True), (1, 3, False), (128, 255, True)]:
            with self.subTest(p=p, u=u):
                v = tree([p] + [0] * 6, [u] + [255] * 6)
                expected = ((3, 1, 2, 3, 2, 0x991110) if accept
                            else (1, 0, 1, 2, 1, 0x9910))
                self.assertEqual(replay.predict(v), expected)

    def test_rejected_ancestor_masks_accepted_children(self):
        v = tree([0] + [255] * 6, [255] * 7)
        self.assertEqual(replay.predict(v), (0x25, 5, 3, 4, 3, 0x99151210))

    def test_rank_depth_then_probability_then_lower_index(self):
        v = tree([255, 255, 255, 255, 255, 128, 128], [255] * 7)
        self.assertEqual(replay.predict(v), (0xff, 6, 4, 5, 4, 0x9916131110))
        v = tree([255, 255, 255, 255, 255, 128, 129], [255] * 7)
        self.assertEqual(replay.predict(v), (0xff, 7, 4, 5, 4, 0x9917141110))


class ReplayTests(unittest.TestCase):
    def setUp(self):
        # Synthetic root-only traces. Each prompt starts a new token chain.
        self.vec, self.meta, self.rtl = [], [], []
        for prompt in range(4):
            for step in range(16):
                root = 40 * prompt + step
                bonus = root + 1
                self.vec.append("T 8d1200 ffffffffffffffff 00000000000000ff "
                                f"ffffffffffffff00 17161514131211{root:02x} {bonus:02x}")
                self.rtl.append(f"01 0 1 2 1 000000{bonus:02x}{root:02x}")
                self.meta.append(dict(
                    prompt_idx=prompt, step=step, parents=[0, 0, 0, 1, 1, 2, 3, 4],
                    q_probs=[255] * 8, p_probs=[255] + [0] * 7, u_rands=[0] + [255] * 7,
                    best_leaf=0, best_depth=1, rtl_total_emitted=2, new_tokens_added=1,
                ))

    def test_inputs_and_replay(self):
        self.assertEqual(replay.verify(self.vec, self.meta), 64)
        self.assertEqual(replay.verify(self.vec, self.meta, self.rtl), 64)

    def test_mutate_every_output_column(self):
        # Valid widths/ranges, including a nonzero padding byte in committed.
        for column, value in enumerate(("03", "5", "2", "3", "2", "0100000100")):
            with self.subTest(column=column):
                fields = self.rtl[0].split()
                fields[column] = value
                corrupted = [" ".join(fields)] + self.rtl[1:]
                with self.assertRaisesRegex(ValueError, f"RTL {replay.Output._fields[column]}:"):
                    replay.verify(self.vec, self.meta, corrupted)

    def test_wrong_payload_and_reordered_outputs(self):
        for first in ("01 0 1 2 1 0000000101", "01 0 1 2 1 0000000001"):
            with self.assertRaisesRegex(ValueError, "RTL committed"):
                replay.verify(self.vec, self.meta, [first] + self.rtl[1:])
        with self.assertRaisesRegex(ValueError, "RTL committed"):
            replay.verify(self.vec, self.meta, self.rtl[::-1])

    def test_exact_row_counts(self):
        for i, source in enumerate((self.vec, self.meta, self.rtl)):
            for rows in ([], source[:-1], source + source[:1]):
                with self.subTest(source=i, count=len(rows)):
                    args = [self.vec, self.meta, self.rtl]
                    args[i] = rows
                    with self.assertRaisesRegex(ValueError, "exactly 64"):
                        replay.verify(*args)

    def test_bad_vectors(self):
        first = self.vec[0]
        for bad in ("", first[1:], first.replace("T", "A"), first.replace("8d1200", "8d1201"),
                    first.replace("8d1200", "8d12z0"), first + " extra", first[:-1], first + "0",
                    first.replace("1716", "x716"), first.replace("ffff ", "00ff ", 1),
                    first.replace("ffff ", "fffe ", 1), first.replace("00ff ", "00fe ", 1),
                    first.replace("ff00 ", "ff01 ", 1)):
            with self.subTest(row=bad), self.assertRaises(ValueError):
                replay.parse_vector(bad)

    def test_bad_rtl_grammar(self):
        first = self.rtl[0]
        for bad in ("", first[:-1], first + "0", first + " 1", first.replace("01 ", "x1 "),
                    first.replace(" 0 ", " 8 "), first.replace("0100", "01z0")):
            with self.subTest(row=bad), self.assertRaisesRegex(ValueError, "malformed RTL"):
                replay.verify(self.vec, self.meta, [bad] + self.rtl[1:])

    def test_bonus_chain(self):
        self.vec[1] = self.vec[1].replace("1101 ", "1100 ")
        with self.assertRaisesRegex(ValueError, "row 2: root token"):
            replay.verify(self.vec, self.meta)

    def test_metadata_fields_and_types(self):
        for key in self.meta[0]:
            row = self.meta[0].copy()
            del row[key]
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "metadata " + key):
                replay.verify(self.vec, [row] + self.meta[1:])
        for key, bad in (("step", False), ("best_depth", 1.0), ("prompt_idx", 1),
                         ("p_probs", [255, False] + [0] * 6), ("q_probs", [254] * 8)):
            row = dict(self.meta[0], **{key: bad})
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "metadata " + key):
                replay.verify(self.vec, [row] + self.meta[1:])
        with self.assertRaisesRegex(ValueError, "duplicate metadata key"):
            replay.unique_object([("step", 0), ("step", 0)])


if __name__ == "__main__":
    unittest.main()
