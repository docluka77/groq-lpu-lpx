"""Exercise the DOT point parser independently of licensed tools."""
import unittest

from check_dot_dc import TOP, check_points


def fixture():
    # Keep the fixture independent of the checker's signal dictionaries.
    points = []
    for signal in ("valid_o", "block_zero_skipped_o", "nan_inf_flag_o", "dot_accum_o",
                   "unaccum_dot_o", "dot_fp32_o", "zero_skip_lanes_o"):
        bits = 6 if signal == "zero_skip_lanes_o" else 32 if "dot" in signal else 1
        for i in range(bits):
            points.append(("Port", signal + (f"[{i}]" if bits > 1 else "")))
            points.append(("DFF", signal + "_reg" + (f"_{i}_" if bits > 1 else "")))
    for signal, bits in (("valid", 1), ("accum_en", 1), ("accum_clear", 1), ("nan_inf", 1),
                         ("block_zero_skip", 1), ("act_scale", 8), ("wt_scale", 8),
                         ("tree_sum", 32), ("zero_skip_lanes", 6)):
        for i in range(bits):
            points.append(("DFF", f"s1_{signal}_q_reg" + (f"_{i}_" if bits > 1 else "")))
    return "\n".join(f"  Ref  {kind}  r:/WORK/{TOP}_P_LANES16/{name}\n"
                     f"  Impl {kind}  i:/WORK/{TOP}/{name}" for kind, name in points)


class DotPoints(unittest.TestCase):
    def test_complete(self):
        check_points(fixture())

    def test_duplicate_bit(self):
        with self.assertRaises(ValueError):
            check_points(fixture().replace("sum_q_reg_31_", "sum_q_reg_30_"))

    def test_wrong_pair(self):
        left = f"i:/WORK/{TOP}/s1_tree_sum_q_reg_1_"
        right = left.replace("reg_1_", "reg_2_")
        with self.assertRaisesRegex(ValueError, "mismatched"):
            check_points(fixture().replace(left, "@swap").replace(right, left).replace("@swap", right))

    def test_cut(self):
        with self.assertRaises(ValueError):
            check_points(fixture().replace("Impl DFF", "Impl Cut", 1))


if __name__ == "__main__":
    unittest.main()
