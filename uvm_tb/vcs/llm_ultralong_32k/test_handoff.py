from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from replay_handoff import check_poison, observations, replace_state


class HandoffTests(unittest.TestCase):
    def test_stale_state_removed(self):
        lines = "0 0 2 18 stale\n1 0 2 18 other\n0 0 2 19 stale\n"
        self.assertEqual(replace_state(lines, ["max", "out"]),
                         "0 0 2 18 max\n1 0 2 18 other\n0 0 2 19 out\n")
        for changed in (lines.splitlines(True)[0], lines + lines):
            with self.assertRaises(ValueError):
                replace_state(changed, ["max", "out"])

    def test_output_corruption(self):
        goal = [(100, 1, "02"*16), (106, 2, "11"*16)]
        poison = "03"*16
        a = "READBACK cyc=100 chip=1 data=" + goal[0][2] + "\n"
        b = f"[PROG_DATA] mismatch cyc=106 chip=2 got={poison} want={goal[1][2]}\n"
        end = "UVM_ERROR : 0\nUVM_FATAL : 1\n"
        check_poison(1, a + b + end, goal, 1, poison)
        for bad in (b, a+b+b, a+b.replace("106", "107"), a+b.replace(poison, "00"*16),
                    a+a+b, a+b+"[NEW_UVM_PASS]\n"):
            with self.assertRaises(ValueError):
                check_poison(1, bad+end, goal, 1, poison)

    def test_bad_capture(self):
        with TemporaryDirectory() as d:
            oracle = Path(d) / "expected"
            log = Path(d) / "log"
            data = ["AA" * 16, "12" * 16]
            oracle.write_text(f"100 1 {data[0]}\n106 2 {data[1]}\n")
            a = f"READBACK cyc=100 chip=1 data={data[0]}\n"
            b = f"READBACK cyc=106 chip=2 data={data[1]}\n"
            done = "UVM_INFO observer [NEW_UVM_PASS]\nUVM_ERROR : 0\nUVM_FATAL : 0\n"
            log.write_text(a + b + done)
            self.assertEqual(observations(log, oracle)[1], (106, 2, data[1]))
            for bad in (b + a, a, a + a + b, a + b.replace("106", "105"),
                        a + b.replace("12", "ZZ"), a + b.replace("12", "00")):
                log.write_text(bad + done)
                with self.assertRaises(ValueError):
                    observations(log, oracle)
            log.write_text(a + b + done.replace("ERROR : 0", "ERROR : 1"))
            with self.assertRaises(ValueError):
                observations(log, oracle)


if __name__ == "__main__":
    unittest.main()
