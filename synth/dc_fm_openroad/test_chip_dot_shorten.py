import tempfile
import unittest
from pathlib import Path

from chip_dot_shorten import compare, margins, plan

NAME = "dot_wt_stream_i[86]"


class ShortenTest(unittest.TestCase):
    def test_both_corners_required(self):
        self.assertEqual(plan({NAME: 360}, {}), {})
        self.assertEqual(plan({NAME: 360}, {NAME: 50}), {})
        self.assertEqual(plan({NAME: 360}, {NAME: 160}), {NAME: 2})
        self.assertEqual(plan({NAME: 800}, {NAME: 810}), {NAME: 12})

    def test_minimum_and_coverage(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)/"report"
            head = "Startpoint Endpoint Slack\n---------------\n"
            row = NAME + " (input) _123_/D (DFFx1) "
            path.write_text(head + row + "210.4560\n" + row + "-1.0000\n")
            self.assertEqual(margins(path), {NAME: -1.0})
            path.write_text(head + row.replace("dot_wt", "other") + "210.4560\n")
            with self.assertRaises(ValueError):
                margins(path)

    def test_reject_logic_change(self):
        with tempfile.TemporaryDirectory() as temp:
            a,b = (Path(temp)/n for n in ("before","after"))
            head = "module groq_lpu_chip_top (clk); wire lpx_hold_1;" + \
                " BUFx2_ASAP7_75t_R lpx_hold_1_src (.A(d), .Y(lpx_hold_1));"
            a.write_text(head + " wire lpx_hold_2; BUFx2_ASAP7_75t_R lpx_hold_2_src (.A(lpx_hold_1), .Y(lpx_hold_2));"
                         " INVx1_ASAP7_75t_R a (.A(lpx_hold_2), .Y(n)); endmodule")
            b.write_text(head + " INVx1_ASAP7_75t_R a (.A(lpx_hold_1), .Y(x)); endmodule")
            with self.assertRaisesRegex(ValueError, "logic changed"):
                compare(a, b, 2, 1)


if __name__ == "__main__":
    unittest.main()
