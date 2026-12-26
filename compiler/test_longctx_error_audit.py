#!/usr/bin/env python3
"""Small, deterministic unit tests. No full fixture, simulator, or files needed."""

import hashlib
import unittest

import numpy as np

if __package__:
    from . import longctx_error_audit as audit
else:
    import longctx_error_audit as audit


class Arithmetic(unittest.TestCase):
    def test_rne_signed_ties(self):
        x = np.array([-10, -6, -5, -2, -1, 0, 1, 2, 5, 6, 10, 127, 128])
        np.testing.assert_array_equal(audit.rne(x, 4), [-2, -2, -1, 0, 0, 0, 0, 0, 1, 2, 2, 32, 32])

    def test_lut_endpoints(self):
        delta = np.array([-128, -64, -63, -56, -48, -40, -32, -24, -16, -8, -1, 0])
        np.testing.assert_array_equal(audit.lut(delta), [1, 1, 8, 15, 23, 31, 39, 55, 71, 95, 123, 127])

    def test_unchanged_maximum(self):
        state = audit.State(np.array([7]), np.array([[-64, -32, 31, 32, 64]]), np.array([1.0]))
        stats = {}
        narrow, _ = audit.rescale(state, state.peak, audit.Level.AS_BUILT, stats, False)
        wide, _ = audit.rescale(state, state.peak, audit.Level.WIDE_PRODUCT, {}, False)
        np.testing.assert_array_equal(narrow, [[-32, -32, 31, 32, 32]])
        np.testing.assert_array_equal(wide, state.numerator)
        self.assertEqual(stats["vmul_clips_at_unchanged_max"], 3)
        self.assertEqual(stats["vmul_before_shift"], {"elements": 5, "below": 1, "above": 2})

    def test_every_alpha_code(self):
        state = audit.State(np.array([-64, -40, -16, -8, 0]), np.full((5, 16), 12), np.ones(5))
        stats = {}
        y, mass = audit.rescale(state, np.zeros(5, dtype=int), audit.Level.AS_BUILT, stats, False)
        np.testing.assert_array_equal(y[:, 0], [0, 3, 6, 9, 12])
        np.testing.assert_array_equal(mass, [0, 0.25, 0.5, 0.75, 1])
        self.assertEqual(stats["alpha_codes_per_vector"], [1] * 5)

    def test_fp64_online_matches_flat_softmax(self):
        dots = np.arange(512, dtype=np.int64) - 250
        values = (np.arange(512 * 16).reshape(512, 16) % 29) - 17
        first, final, _ = audit.predict(dots, values, audit.Level.FP64)
        for state, n in ((first, 256), (final, 512)):
            w = np.exp(dots[:n] / 256.0)
            np.testing.assert_allclose(state.numerator[0] / state.mass[0],
                                       np.average(values[:n], axis=0, weights=w), atol=1e-12)

    def test_two_tiles_per_chip_and_relay(self):
        dots = np.zeros(512, dtype=np.int64)
        values = np.ones((512, 16), dtype=np.int64)
        first, merged, counts = audit.predict(dots, values, audit.Level.AS_BUILT)
        _, wide, _ = audit.predict(dots, values, audit.Level.WIDE_PRODUCT)
        # Each tile rounds 16 * 127 / 128 to 16. After the first pair of
        # chips reaches 64, pre-shift clipping limits each addend to 32.
        np.testing.assert_array_equal(first.numerator, np.full((1, 16), 64))
        np.testing.assert_array_equal(merged.numerator, first.numerator)
        np.testing.assert_array_equal(wide.numerator, np.full((1, 16), 127))
        for key in ("pass0", "pass1"):
            for stage, calls in (("tiles", 8), ("tree1", 8), ("tree2", 4), ("tree3", 2)):
                self.assertEqual(counts[key][stage]["alpha_codes_per_vector"], [0, 0, 0, 0, calls])
        self.assertEqual(counts["relay"]["vmul_before_shift"]["above"], 32)


class Handoff(unittest.TestCase):
    def setUp(self):
        self.rows = [[10, 1, "fe" * 16], [16, 2, "ff" + "00" * 14 + "7f"]]
        self.logs = [
            (f"simv +ntb_random_seed={seed} +MODE_DIR=case\n"
             f"READBACK cyc=10 chip=1 data={self.rows[0][2]}\n"
             f"READBACK cyc=16 chip=2 data={self.rows[1][2]}\n"
             "UVM_INFO bench [NEW_UVM_PASS] imem=1 cycles=35 readbacks=2 crc_recovered=0\n"
             "UVM_ERROR : 0\nUVM_FATAL : 0\n").encode() for seed in (9953, 9954)]
        self.receipt = {
            "inputs": {"archive/03_prog_test_9953/sim.log": hashlib.sha256(self.logs[0]).hexdigest()},
            "replays": {"observed": {"sim_log_sha256": hashlib.sha256(self.logs[1]).hexdigest()}},
            "pass0_readbacks": self.rows, "pass1_readbacks": self.rows,
        }
        self.state = audit.State(np.array([-2]), np.array([[127] + [0] * 14 + [-1]]), np.ones(1))

    def test_signed_little_endian(self):
        _, records = audit.verify_receipt(*self.logs, self.receipt)
        for pair in records:
            result = audit.verify_words(self.state, pair, "fixture")
            np.testing.assert_array_equal(result, self.state.numerator[0])

    def test_wrong_origin(self):
        for i in range(2):
            with self.subTest(index=i), self.assertRaisesRegex(ValueError, "hash mismatch"):
                logs = self.logs.copy()
                logs[i] += b"\n"
                audit.verify_receipt(*logs, self.receipt)
        self.receipt["pass1_readbacks"] = self.rows[:1]
        with self.assertRaisesRegex(ValueError, "differ from handoff"):
            audit.verify_receipt(*self.logs, self.receipt)

    def test_bad_logs(self):
        log = self.logs[0]
        for bad in (log.replace(b"chip=1", b"chip=2"), log.replace(b"data=fe", b"data=xx"),
                    log.replace(b"FATAL : 0", b"FATAL : 1"), log.replace(b"9953", b"9954"),
                    log.replace(b"NEW_UVM_PASS", b"FAIL"), log + b"READBACK cyc=99\n"):
            with self.subTest(log=bad), self.assertRaises(ValueError):
                audit.parse_log(bad, 9953)

    def test_one_lane_corruption(self):
        for index, name in enumerate(("maximum", "output")):
            rows = [row.copy() for row in self.rows]
            rows[index][2] = "03" + rows[index][2][2:]
            with self.subTest(index=index), self.assertRaisesRegex(ValueError, name + " mismatch"):
                audit.verify_words(self.state, rows, "fixture")


if __name__ == "__main__":
    unittest.main()
