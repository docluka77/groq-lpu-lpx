from hashlib import sha256
import unittest

from chip_fifo_bypass import select

DETAIL = b"""  ^ _12_/CLK (DFFASRHQNx1_ASAP7_75t_R)
  v _12_/QN (DFFASRHQNx1_ASAP7_75t_R)
   source (net)
  v lpx_eco_b0/A (BUFx5_ASAP7_75t_R)
  v lpx_eco_b0/Y (BUFx5_ASAP7_75t_R)
   lpx_eco_n0 (net)
  1.0  0.0  10.0 v _34_/A (INVx1_ASAP7_75t_R)
  ^ _34_/Y (INVx1_ASAP7_75t_R)
"""
LABEL = "D:u_axis_bridge.gen_async_cdc.u_cdc_fifo.rd_bin_next [2]"


def fixture(ss=DETAIL):
    data = dict(tt=DETAIL, ss=ss)
    rows = {c + "_from_fifo2": dict(search="fixed_launch", start="_12_/QN", launch=LABEL,
                                    nets=["source"], detail_slack_ps=-1, corner=c,
                                    detail_sha256=sha256(d).hexdigest()) for c, d in data.items()}
    return rows, data, {"_12_": LABEL}


class PointerSelection(unittest.TestCase):
    def test_only_positive_branch(self):
        details, key = select(*fixture())
        self.assertEqual(key, ("_12_/QN", "_34_/A", "source"))
        self.assertNotIn(b"_34_/Y", details["tt"])

    def test_same_sink_required(self):
        with self.assertRaisesRegex(ValueError, "same branch"):
            select(*fixture(DETAIL.replace(b"_34_", b"_35_")))

    def test_wrong_flop(self):
        with self.assertRaisesRegex(ValueError, "source flop"):
            select(*fixture(DETAIL.replace(b"_12_", b"_15_")))

    def test_not_an_inverter(self):
        with self.assertRaisesRegex(ValueError, "inverter"):
            select(*fixture(DETAIL.replace(b"INVx", b"AND2x")))

    def test_detail_binding(self):
        rows, details, names = fixture()
        details["tt"] += b" "
        with self.assertRaisesRegex(ValueError, "Stale"):
            select(rows, details, names)

    def test_wrong_bit_even_if_reports_agree(self):
        rows, details, names = fixture()
        for row in rows.values():
            row["launch"] = names["_12_"] = LABEL.replace("[2]", "[3]")
        with self.assertRaisesRegex(ValueError, "Wrong FIFO"):
            select(rows, details, names)


if __name__ == "__main__":
    unittest.main()
