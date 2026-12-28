import unittest

from chip_imem_compare import compare, get_pins


def setup_rows():
    rows = {}
    for c in ("tt", "ss"):
        for s in ("e", "w", "unnamed"):
            rows[c + "_" + s] = {"start": "_12_/QN", "launch": "INV:u_imem.row_hit [2]"}
        rows[c + "_from_fifo2"] = {"start": "_14_/QN", "launch": "D:fifo.rd_bin_next [2]"}
    return rows


class CompareTest(unittest.TestCase):
    def test_pins(self):
        self.assertEqual(get_pins(setup_rows())["row"][0], "_12_/QN")

    def test_same_label_different_id(self):
        rows = setup_rows()
        rows["tt_e"]["start"] = "_11_/QN"
        with self.assertRaisesRegex(ValueError, "one launch"):
            get_pins(rows)

    def test_unequal_sets(self):
        with self.assertRaisesRegex(ValueError, "Endpoint sets"):
            compare({"one": ("in", 1)}, {"two": ("in", 1)})

    def test_zero_slack_passes(self):
        old = dict(a=("in", -0.1), b=("in", 0), c=("in", 2))
        new = dict(a=("in", 0), b=("in", -1), c=("in", 2))
        self.assertEqual(compare(old, new), dict(gain=1, loss=1, fixed=1, newly_failing=1,
                                                  min_ps=-1, max_ps=0.1))


if __name__ == "__main__":
    unittest.main()
