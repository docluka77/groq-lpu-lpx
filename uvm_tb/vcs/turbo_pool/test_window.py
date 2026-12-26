"""Checks for the common post-prefill window in turbo_pool/check.py."""
from pathlib import Path
import unittest
from unittest.mock import Mock

from check import audit_log, fixed_window


class WindowTests(unittest.TestCase):
    def test_interleaving(self):
        # User 0 finishes two feedback steps before the slow prompt ends.
        a = list(range(1, 16)) + [16, 17, 41]
        b = list(range(20, 35)) + [35, 38, 40]
        result = fixed_window({0: a, 1: b}, {0: 1, 1: 18})
        self.assertEqual(result["last_prompt_cycle"], 34)
        self.assertEqual(result["last_retirement_cycle"], 41)
        self.assertEqual(result["feedback_through_barrier"], 2)
        self.assertEqual(result["aligned_decode_tokens"], 4)
        self.assertEqual(result["aligned_decode_cycles"], 7)
        self.assertEqual(result["aligned_tok_per_mcycle"], 571428.57)
        self.assertEqual(result["first_token_cycles"], dict(count=2, p50=15, p99=17, worst=17))

    def test_single_user(self):
        row = fixed_window({0: list(range(10, 26))}, {0: 9})
        self.assertEqual(row["feedback_through_barrier"], 0)
        self.assertEqual(row["aligned_decode_tokens"], 1)
        self.assertEqual(row["aligned_decode_cycles"], 1)
        self.assertEqual(row["first_token_cycles"]["p50"], 16)

    def test_bad_window(self):
        good = list(range(10, 26))
        for (values, eligible) in [(good, {}), (good, {0: 11}), (good[:-1], {0: 0}),
                                   (good + [25], {0: 0}), (good + [24], {0: 0})]:
            with self.assertRaises(ValueError):
                fixed_window({0: values}, eligible)

    def test_audit_log(self):
        lines = ["USER u=0 quota=16 first=28526"]
        for p in range(16):
            t = 28526 + 10*p
            lines += [f"ADMIT mask=1 cycle={t}", f"BATCH mask=1 cycle={t}",
                      f"PREDICT user=0 pos={p} id=8 cycle={t+2}"]
        lines += ["UVM_INFO [NEW_UVM_PASS] users=1 retired=16 replacements=0",
                  "UVM_ERROR : 0", "UVM_FATAL : 0"]
        log = Mock()
        log.parent = Path("case")
        log.read_text.return_value = "\n".join(lines)
        result = audit_log(log)
        self.assertEqual(result["aligned_decode_cycles"], 10)
        self.assertEqual(result["first_token_cycles"]["p50"], 143)
        log.read_text.return_value = "\n".join(lines).replace("pos=7 ", "pos=6 ")
        with self.assertRaises(ValueError):
            audit_log(log)
        log.read_text.return_value = "\n".join(lines).replace("replacements=0", "replacements=1")
        swapped = audit_log(log)
        self.assertNotIn("first_token_cycles", swapped)
        self.assertNotIn("aligned_decode_cycles", swapped)


if __name__ == "__main__":
    unittest.main()
