"""Negative tests for the full clock-group report reader."""
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from check_chip_groups import read_points, check_worst, electrical

HEADER = "Startpoint Endpoint Slack\n---------------------\n"
GOOD = """Startpoint: x (rising edge-triggered flip-flop clocked by core)
Endpoint: y (rising edge-triggered flip-flop clocked by core)
Path Group: core
Path Type: max
Corner: ss
clock network delay (ideal)
 -7.0152  slack (VIOLATED)
"""


class TestClockGroups(unittest.TestCase):
    def test_coverage(self):
        rows = HEADER + ("x/QN (FF) y/D (FF) -7.0152\n"
                         "data[0] (input port) q/D (FF) 3.0000\n"
                         "z/QN (FF) out (output port) -1.1234\n")
        p = read_points(iter(rows.splitlines()))
        result = check_worst(GOOD, "ss", "core", "max", p)
        self.assertEqual(result["violating"], 2)
        self.assertEqual(result["endpoints"], 3)
        self.assertEqual(result["negative_sum_ps"], -8.1386)

    def test_summary(self):
        row = "x/QN (FF) y/D (FF) -7.0152\n"
        for bad in ["", row + row, "x/QN (FF) y/D (FF) NaN\n"]:
            with self.assertRaises(ValueError):
                read_points(iter((HEADER + bad).splitlines()))

    def test_details(self):
        for a, b in [("core\n", "host_clk\n"), ("ss", "tt"), ("max", "min"),
                     ("VIOLATED", "MET"), ("-7.", "-2."), ("y (", "z (")]:
            with self.subTest(field=b), self.assertRaises(ValueError):
                check_worst(GOOD.replace(a, b), "ss", "core", "max", {"y/D": ("x/QN", -7.0152)})
        with self.assertRaises(ValueError):
            check_worst(GOOD, "ss", "core", "max",
                        {"y/D": ("x/QN", -7.0152), "q/D": ("x/QN", -9.8111)})

    def test_missing_violations(self):
        with TemporaryDirectory() as root:
            d = Path(root)
            (d / "t_worst.rpt").write_text("a/Y -3.1 (VIOLATED)\n")
            (d / "t.rpt").write_text("")
            with self.assertRaises(ValueError):
                electrical(d, "t")
            (d / "t.rpt").write_text("a/Y -3.1 (VIOLATED)\n")
            self.assertEqual(electrical(d, "t"), 1)


if __name__ == "__main__":
    unittest.main()
