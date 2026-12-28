import unittest

from chip_masked_imem import select


def example():
    rows = {}
    for c in ("tt", "ss"):
        rows[c + "_unnamed"] = dict(start="_1_/QN", launch="INV:u_imem.gen_predecode.gen_fetch[1].row_hit [2]")
        rows[c + "_from_fifo2"] = dict(start="_2_/QN", launch="D:u_cdc_fifo.rd_bin_next [2]")
        for i, side in enumerate(("w", "e", "unnamed", "any")):
            name = "unknown" if side == "unnamed" else "INV:core.u_mem_" + side + ".bank_rdata [0]"
            rows[c + "_fifo_" + side] = dict(start="_3_/QN", launch="D:u_cdc_fifo.rd_bin_next [0]",
                                              end=f"_{i+4}_/D", corner=c, capture=name)
    return rows


class MaskedTest(unittest.TestCase):
    def test_separate_launch_and_capture(self):
        pins, targets = select(example())
        self.assertEqual(pins["row"][0], "_1_/QN")
        self.assertEqual(pins["winner"][0], "_3_/QN")
        self.assertEqual(targets["ss_w"]["end"], "_4_/D")

    def test_swapped_side(self):
        rows = example()
        rows["tt_fifo_e"] = rows["tt_fifo_w"]
        with self.assertRaisesRegex(ValueError, "memory side"):
            select(rows)

    def test_mixed_fifo(self):
        rows = example()
        rows["ss_fifo_w"]["start"] = "_2_/QN"
        with self.assertRaisesRegex(ValueError, "competing"):
            select(rows)

    def test_mixed_row(self):
        rows = example()
        rows["tt_unnamed"]["start"] = "_9_/QN"
        with self.assertRaisesRegex(ValueError, "Corner"):
            select(rows)


if __name__ == "__main__":
    unittest.main()
