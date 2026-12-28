import unittest

from chip_imem_tap import tap_edit


NETLIST = b"""  BUFx5_ASAP7_75t_R lpx_eco_b1 (
    .A(root),
    .Y(lpx_eco_n1)
  );
  BUFx10_ASAP7_75t_R lpx_eco_b2 (
    .A(lpx_eco_n1),
    .Y(lpx_eco_n2)
  );
  NAND2x1_ASAP7_75t_R _11_ (
    .A(lpx_eco_n2),
    .B(lpx_eco_n2),
    .Y(out)
  );
"""


def selection(**overrides):
    decode = dict(root="root", depth=2, leaf="lpx_eco_n2", sink="_11_/A")
    decode.update(overrides)
    return {"direct": [decode, {"root": "core.slice_vliw_valid_o [1]"}]}


class TapTest(unittest.TestCase):
    def test_only_requested_input(self):
        [(start, end, value)], tap = tap_edit(NETLIST, selection())
        self.assertEqual(tap["tap"], "lpx_eco_n1")
        self.assertEqual(NETLIST[:start] + value + NETLIST[end:],
                         NETLIST.replace(b".A(lpx_eco_n2)", b".A(lpx_eco_n1)"))

    def test_reject_wrong_depth(self):
        with self.assertRaisesRegex(ValueError, "two-level"):
            tap_edit(NETLIST, selection(depth=1))

    def test_reject_wrong_root(self):
        with self.assertRaisesRegex(ValueError, "chain"):
            tap_edit(NETLIST, selection(root="other"))

    def test_reject_different_pin(self):
        with self.assertRaisesRegex(ValueError, "Unresolved"):
            tap_edit(NETLIST, selection(sink="_11_/C"))


if __name__ == "__main__":
    unittest.main()
