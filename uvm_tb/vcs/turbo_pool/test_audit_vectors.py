"""Synthetic packed-vector and retirement fixtures, independent of model assets."""
import unittest
from pathlib import Path

from audit_vectors import read_reference, check_events, check_launch, check_batches


PROMPT = list(range(1, 16))
PREDICTIONS = [37] * 14 + [510, 37]


def reference():
    widths = (64, 128, 128, 64, 64, 64, 344, 172, 64) * 5 + (64,)
    activations = [" ".join(["0"] * width) for width in widths]
    for pos, token in enumerate(PROMPT + [510]):
        yield str(token)
        yield from activations
        for block in range(16):
            scores = [-4] * 32
            winner = 37
            if block == 0:
                scores[2] = scores[17] = -1
                winner = 2  # first of two equal, negative maxima
            elif block == 1:
                scores[5] = 5  # ID 37 beats every signed negative
            elif block == 2:
                scores[1] = 5  # ID 65 ties the previous block's maximum
            elif block == 15 and pos == 14:
                scores[30] = 6  # changes the next input, not the prompt
                winner = 510
            packed = b"".join(x.to_bytes(4, "little", signed=True) for x in scores)
            yield f"{packed[::-1].hex()} {winner}"


class ReferenceTests(unittest.TestCase):
    def test_signed_prefix_winners_and_feedback(self):
        self.assertEqual(read_reference(reference(), PROMPT, 16), PREDICTIONS)

    def test_mutations(self):
        original = list(reference())
        first = 47
        for label, index, bad in (
            ("prompt", 14 * 63, "510"),
            ("feedback", 15 * 63, "37"),
            ("token overflow", 0, "512"),
            ("tie in block", first, original[first].split()[0] + " 17"),
            ("reversed lanes", first + 1, original[first + 1].split()[0] + " 58"),
            ("tie across blocks", first + 2, original[first + 2].split()[0] + " 65"),
            ("short logits", first, original[first][1:]),
            ("long logits", first, "0" + original[first]),
            ("short stage", 1, "0"),
            ("non-hex stage", 1, "x" + original[1][1:]),
        ):
            with self.subTest(label=label), self.assertRaises(ValueError):
                rows = original.copy()
                rows[index] = bad
                read_reference(iter(rows), PROMPT, 16)
        for rows in (original[:-1], original + ["0"]):
            with self.subTest(length=len(rows)), self.assertRaises(ValueError):
                read_reference(iter(rows), PROMPT, 16)


def predict(user, pos, token, cycle):
    return f"PREDICT user={user} pos={pos} id={token} cycle={cycle}"


class EventTests(unittest.TestCase):
    def test_first_feedback(self):
        rows = [predict(0, i, token, 30000 + i) for i, token in enumerate(PREDICTIONS)]
        for steps, feedback in ((15, 0), (16, 1)):
            stats = check_events(iter(rows[:steps]), [PREDICTIONS], 1, steps, False)
            self.assertEqual(stats["retired"], steps)
            self.assertEqual(stats["feedback"], feedback)
            self.assertEqual(stats["replacements"], 0)
        with self.assertRaises(ValueError):
            check_events(iter(rows[:-1]), [PREDICTIONS], 1, 16, False)

    def test_variable_swap(self):
        # Quotas 4 and 3. After one and two retirements respectively,
        # owners 0 and 1 restart from position zero of the other stream.
        ids = [[10, 11, 12, 13], [20, 21, 22, 23]]
        rows = [
            predict(0, 0, 10, 30001),
            "REPLACE user=0 ref=1 cycle=30001",
            predict(1, 0, 20, 30002),
            predict(1, 1, 21, 30003),
            "REPLACE user=1 ref=0 cycle=30003",
            predict(0, 0, 20, 30004),
            predict(1, 0, 10, 30005),
            predict(0, 1, 21, 30006),
            predict(0, 2, 22, 30007),
        ]
        stats = check_events(iter(rows), ids, 2, 4, True)
        self.assertEqual(stats["retired"], 7)
        self.assertEqual(stats["feedback"], 0)
        self.assertEqual(stats["replacements"], 2)
        for label, bad in (
            ("wrong stream", rows[:1] + ["REPLACE user=0 ref=0 cycle=30001"] + rows[2:]),
            ("missing swap", rows[:1] + rows[2:]),
            ("premature swap", [rows[1], rows[0]] + rows[2:]),
            ("late swap", rows[:1] + [rows[2], rows[1]] + rows[3:]),
            ("double swap", rows[:2] + rows[1:]),
            ("stale ID", rows[:5] + [predict(0, 0, 10, 30004)] + rows[6:]),
            ("no reset", rows[:5] + [predict(0, 1, 20, 30004)] + rows[6:]),
            ("extra retirement", rows + [predict(1, 1, 11, 30008)]),
        ):
            with self.subTest(label=label), self.assertRaises(ValueError):
                check_events(iter(bad), ids, 2, 4, True)



class TraceIntegrity(unittest.TestCase):
    def test_launch(self):
        cmd = "/run/x/simv +UVM_TESTNAME=turbo_test +ntb_random_seed=9261 +UVM_VERBOSITY=UVM_LOW "
        cmd += "+DIR=/run/x +USERS=32 +STEPS=20 +CLEAN +SPARSE"
        summary = "UVM_INFO /tb.sv(324) @ 1: uvm_test_top [NEW_UVM_PASS] N=64 retired=640"
        lines = [cmd, summary, "UVM_ERROR : 0", "UVM_FATAL : 0"]

        def check(log):
            return check_launch(log, Path("/run/x"), "turbo_test", "9261",
                                "+DIR={work} +USERS=32 +STEPS=20 +CLEAN +SPARSE")
        self.assertEqual(check(lines)["retired"], 640)
        for wrong in (cmd.replace("9261", "9262"), cmd.replace(" +SPARSE", ""),
                      cmd.replace("+DIR=/run/x", "+DIR=/other")):
            with self.assertRaises(ValueError):
                check([wrong] + lines[1:])
        for wrong in (lines + [summary], lines + ["Assertion s failed"],
                      lines + ["Error-[SAMPLE]"], lines + ["UVM_FATAL /tb(1)"],
                      [cmd, summary.replace("UVM_INFO ", "")] + lines[2:],
                      [cmd, summary + " retired=640"] + lines[2:], lines[:-1]):
            with self.assertRaises(ValueError):
                check(wrong)

    def test_batches(self):
        lines = ["ADMIT mask=0000000000000003 cycle=10",
                 "BATCH mask=0000000000000003 cycle=10",
                 "PREDICT user=0 pos=0 id=1 cycle=30",
                 "ADMIT mask=0000000000000001 cycle=31",
                 "PREDICT user=1 pos=0 id=2 cycle=32",
                 "BATCH mask=0000000000000001 cycle=33",
                 "PREDICT user=0 pos=1 id=2 cycle=48"]
        self.assertEqual(check_batches(lines, 2), {"batches": 2, "singles": 1})
        for wrong in (lines[1:], lines[:-1], lines[:1] + lines,
                      lines[:2] + [lines[3]] + lines[2:],
                      [lines[0], lines[1].replace("03 ", "02 ")] + lines[2:]):
            with self.assertRaises(ValueError):
                check_batches(wrong, 2)


if __name__ == "__main__":
    unittest.main()
