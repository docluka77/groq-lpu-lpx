"""Reject incomplete or inconsistent DOT state relations and AIG interfaces."""
from pathlib import Path
import tempfile
import unittest

from dot_state_cec import BITS, COPIES, STATES, TOP, TYPE, expose_state, pairs
from dot_state_aig import tags


def line(k, j):
    name, index = k
    return (f"  Ref   DFF  Name(Last) r:/WORK/{TOP}_P_LANES16/{name}_reg[{index}]\n"
            f"  Impl  DFF  Func(Last) i:/WORK/{TOP}/_{j}_/q_int_reg\n")


def example():
    cells = {f"_{i}_": dict(type=TYPE, connections=dict(CLK=[2], D=[4+i], QN=[300+i],
                                                       SETN=["1"], RESETN=[3]))
             for i in range(161)}
    return dict(ports=dict(clk=dict(bits=[2]), rst_n=dict(bits=[3])),
                netnames=dict(q=dict(bits=list(range(300, 461)))), cells=cells)


class StateTest(unittest.TestCase):
    def setUp(self):
        self.report = "".join(line(k, j) for j, k in enumerate(STATES))
        self.pair = pairs(self.report)

    def test_unproved_sign_is_not_an_input(self):
        design = example()
        expose_state(design, self.pair, True)
        self.assertEqual(len(design["ports"]["present"]["bits"]), 161)
        nxt = design["ports"]["successor"]["bits"]
        self.assertEqual(len(nxt), 164)
        self.assertEqual([nxt[BITS.index(k)] for k in sorted(COPIES)], [nxt[47]] * 3)
        self.assertEqual(len(set(nxt)), 161)
        self.assertTrue(all(c["type"] == "$_NOT_" for c in design["cells"].values()))

    def test_ambiguous_pair(self):
        for bad in (self.report.replace("_5_/q_int", "_6_/q_int"),
                    self.report + line(STATES[0], 0),
                    self.report.replace("s1_tree_sum_q_reg[28]", "s1_tree_sum_q_reg[31]")):
            with self.assertRaises(ValueError):
                pairs(bad)

    def test_clock_and_reset(self):
        for pin, value in (("CLK", 3), ("RESETN", 2), ("SETN", "0")):
            design = example()
            design["cells"]["_1_"]["connections"][pin] = [value]
            with self.assertRaisesRegex(ValueError, "polarity"):
                expose_state(design, self.pair, True)

    def test_missing_bit(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "short.aig"
            path.write_bytes(b"aig 442 442 0 269 0\n" + b"0\n" * 269 + b"i0 clk\nc\n")
            with self.assertRaisesRegex(ValueError, "incomplete"):
                tags(path)


if __name__ == "__main__":
    unittest.main()
