import unittest

from chip_imem_sibling import sibling_edit
from test_chip_imem_tap import NETLIST, selection


SECOND = b"""  BUFx5_ASAP7_75t_R lpx_eco_b3 (
    .A(root),
    .Y(lpx_eco_n3)
  );
  BUFx10_ASAP7_75t_R lpx_eco_b4 (
    .A(lpx_eco_n3),
    .Y(lpx_eco_n4)
  );
"""


class SiblingTest(unittest.TestCase):
    def test_sibling_only(self):
        data = SECOND + NETLIST
        [(lo, hi, value)], selected = sibling_edit(data, selection())
        self.assertEqual(selected["parent"], "lpx_eco_n1")
        self.assertEqual(selected["tap"], "lpx_eco_n3")
        self.assertEqual(data[:lo] + value + data[hi:], data.replace(b".A(lpx_eco_n2)", b".A(lpx_eco_n3)"))

    def test_no_sibling(self):
        with self.assertRaisesRegex(ValueError, "one matching"):
            sibling_edit(NETLIST, selection())

    def test_wrong_root(self):
        with self.assertRaisesRegex(ValueError, "one matching"):
            sibling_edit(SECOND.replace(b"(root)", b"(other)") + NETLIST, selection())

    def test_wrong_children(self):
        with self.assertRaisesRegex(ValueError, "Asymmetric"):
            sibling_edit(SECOND.replace(b"BUFx10", b"BUFx4") + NETLIST, selection())


if __name__ == "__main__":
    unittest.main()
