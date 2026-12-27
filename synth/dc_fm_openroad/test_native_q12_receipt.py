"""Small netlist-format regression for the FM-399 connection audit."""
from pathlib import Path
import tempfile
import unittest

from native_q12_receipt import check_undriven


class ConnectionTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)/"unit"
        (self.root/"dc").mkdir(parents=True)
        (self.root/"fmwork").mkdir()
        self.detail = self.root/"fmwork/formality.log"
        self.detail.write_text("Info:  Net i:/WORK/unit_DW01_add_1/SUM[0] is undriven.\n"
                               "Info:  Net i:/WORK/unit_DW01_add_1/CO is undriven.\n")
        self.fm = "Warning: 0 (2) undriven nets found in design (FM-399)"
        self.source = """module unit_DW01_add_1 ( A, SUM, CO );
  input [2:0] A;
  output [2:0] SUM;
  output CO;
  assign SUM[2:1] = A[2:1];
endmodule
module unit ( a, y );
  input [2:0] a;
  output [1:0] y;
  wire SYNOPSYS_UNCONNECTED_1;
  unit_DW01_add_1 add ( .A(a), .SUM({y[1:0], SYNOPSYS_UNCONNECTED_1}) );
endmodule
"""

    def check(self, netlist):
        (self.root/"dc/unit_dc.v").write_text(netlist)
        return check_undriven(self.root, self.fm)

    def test_open_and_unused(self):
        self.assertEqual(self.check(self.source), {"nets": 2, "omitted": 1, "unused_wire": 1})

    def test_wrong_bit_or_width(self):
        for bus in ("SYNOPSYS_UNCONNECTED_1, y[1:0]", "y[0], SYNOPSYS_UNCONNECTED_1"):
            with self.assertRaises(ValueError):
                self.check(self.source.replace("y[1:0], SYNOPSYS_UNCONNECTED_1", bus))

    def test_real_load(self):
        with self.assertRaises(ValueError):
            self.check(self.source.replace("  unit_DW01", "  buf b (tap, SYNOPSYS_UNCONNECTED_1);\n  unit_DW01"))

    def test_connected_carry(self):
        with self.assertRaises(ValueError):
            self.check(self.source.replace(".A(a)", ".A(a), .CO(y[0])"))

    def test_truncated_detail(self):
        self.detail.write_text("")
        with self.assertRaises(ValueError):
            self.check(self.source)


if __name__ == "__main__":
    unittest.main()
