"""Cascaded positive pad buffers must still collapse to the same chip."""
import unittest

from check_chip_delay import collapse


class PadTest(unittest.TestCase):
    def chain(self):
        return [b"wire lpx_pad_1", b"wire lpx_pad_2",
                b"BUFx12_ASAP7_75t_R lpx_pad_1_src (.A(lpx_pad_1), .Y(lpx_pad_2))",
                b"BUFx12_ASAP7_75t_R lpx_pad_2_src (.A(lpx_pad_2), .Y(kv_out_scale_o[5]))",
                b"CKINVDCx20_ASAP7_75t_R drv (.A(a), .Y(lpx_pad_1))"]

    def test_chain(self):
        self.assertEqual(collapse(self.chain(), 2),
                         [b"CKINVDCx20_ASAP7_75t_R drv (.A(a), .Y(kv_out_scale_o[5]))"])

    def test_reject(self):
        for old, new in ((b"BUFx12", b"INVx12"), (b".Y(lpx_pad_2)", b".Y(lpx_pad_1)"),
                         (b".Y(lpx_pad_2)", b".Y(random_net)")):
            rows = self.chain()
            rows[2] = rows[2].replace(old, new)
            with self.assertRaises(ValueError):
                collapse(rows, 2)


if __name__ == "__main__":
    unittest.main()
