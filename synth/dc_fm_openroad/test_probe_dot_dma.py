"""Sensitivity tests for fixed launch and capture selection."""
import unittest

from probe_dot_dma import parse, targets


def signals(width):
    result = {"_1_": "INV:csr_dot_zero_skip_en"}
    for bit in range(4):
        result[f"_{bit+2}_"] = (
            f"D:gen_axis_cdc_bridge.u_axis_bridge.gen_async_cdc.u_cdc_fifo.rd_bin_next [{bit}]")
    for bit in ([*range(28), 31] if width == 29 else range(32)):
        result[f"_{bit+6}_"] = f"D:gen_lpx_engines.u_lpx_dot.tree_sum_comb [{bit}]"
    return result


class DirectedPaths(unittest.TestCase):
    def test_captures(self):
        for width in (29, 32):
            s = targets(signals(width))
            self.assertEqual(s["ptr"], ["_2_", "_3_", "_4_"])
            self.assertEqual(len(s["sums"]), width)
            self.assertEqual(s["sums"][-1], "_37_/D")

    def test_ambiguous_or_missing(self):
        for key in ("_1_", "_2_", "_5_", "_37_"):
            m = signals(29)
            del m[key]
            with self.assertRaises(ValueError):
                targets(m)
            m = signals(32)
            m["_100_"] = m[key]
            with self.assertRaises(ValueError):
                targets(m)

    def test_one_core_max_path(self):
        path = ("Startpoint: _1_ (flip-flop)\nEndpoint: _37_ (flip-flop)\n"
                "Path Group: core\nPath Type: max\nCorner: ss\n -4.1500 slack (VIOLATED)\n")
        self.assertEqual(parse(path, "ss")["slack_ps"], -4.15)
        for bad in ("", path * 2, path.replace("ss", "tt"), path.replace("max", "min"),
                    path.replace("core", "host_clk"), path.replace("slack", "delay")):
            with self.assertRaises(ValueError):
                parse(bad, "ss")
