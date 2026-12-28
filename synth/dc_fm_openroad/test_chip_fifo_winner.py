import unittest

from chip_fifo_winner import select
from test_chip_fifo_bypass import DETAIL, LABEL, fixture


def winners(ss=DETAIL):
    rows, data, names = fixture(ss)
    result = {}
    for c in ("tt", "ss"):
        row = rows[c + "_from_fifo2"]
        del row["search"]
        row["launch"] = names["_12_"] = LABEL.replace("[2]", "[0]")
        result[c + "_fifo_any"] = row
    return result, data, names


class WinnerTest(unittest.TestCase):
    def test_fresh_winner(self):
        _, pins = select(*winners())
        self.assertEqual(pins, ("_12_/QN", "_34_/A", "source"))

    def test_different_winners(self):
        with self.assertRaisesRegex(ValueError, "Different"):
            select(*winners(DETAIL.replace(b"_34_", b"_35_")))

    def test_no_fixed_search(self):
        rows, data, names = winners()
        rows["tt_fifo_any"]["search"] = "fixed_launch"
        with self.assertRaisesRegex(ValueError, "winner"):
            select(rows, data, names)

    def test_stale(self):
        rows, data, names = winners()
        data["ss"] += b" "
        with self.assertRaisesRegex(ValueError, "Stale"):
            select(rows, data, names)

    def test_no_gray(self):
        rows, data, names = winners()
        rows["tt_fifo_any"]["launch"] = names["_12_"] = LABEL.replace("rd_bin", "rd_gray")
        with self.assertRaisesRegex(ValueError, "winner"):
            select(rows, data, names)


if __name__ == "__main__":
    unittest.main()
