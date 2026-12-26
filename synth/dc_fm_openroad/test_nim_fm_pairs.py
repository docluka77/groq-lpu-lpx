"""Check that register hints are rejected when net names or geometry disagree."""
import unittest
from unittest.mock import patch
import nim_fm_pairs as mapping


class DeskewNames(unittest.TestCase):
    def setUp(self):
        self.nets = {"buf_data": {"bits": list(range(512))},
                     "buf_target_cycle": {"bits": list(range(512, 576))},
                     "buf_valid": {"bits": list(range(576, 580))}}
        self.module = dict(netnames=self.nets, cells={
            str(i): dict(type="$_DFF_PN0_", connections=dict(Q=[i]))
            for i in range(885)})
        self.cells = {str(i): f"_{i}_" for i in range(885)}

    def test_unpacking(self):
        pairs = mapping.names(self.module, self.cells)
        self.assertEqual(len(pairs), 580)
        self.assertEqual(pairs["buf_data_reg[3][0]"], "_0_")
        self.assertEqual(pairs["buf_data_reg[0][127]"], "_511_")
        self.assertEqual(pairs["buf_target_cycle_reg[0][15]"], "_575_")
        self.assertEqual(pairs["buf_valid_reg[0]"], "_576_")
        self.assertEqual(pairs["buf_valid_reg[3]"], "_579_")

    def test_wrong_depth(self):
        self.nets["buf_valid"]["bits"].pop()
        with self.assertRaisesRegex(ValueError, "geometry"):
            mapping.names(self.module, self.cells)

    def test_duplicate_driver(self):
        self.module["cells"]["1"]["connections"]["Q"] = [0]
        with self.assertRaisesRegex(ValueError, "Duplicate Q"):
            mapping.names(self.module, self.cells)

    def test_aliased_bits(self):
        self.nets["buf_data"]["bits"][1] = 0
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            mapping.names(self.module, self.cells)

    def test_renaming(self):
        def gate(cell, d):
            return ("DFFHQNx1_ASAP7_75t_R", cell, [("CLK", "clk"), ("D", d)])
        full = [gate("a", "\\$x"), gate("b", "\\$x")]
        short = [gate("_1_", "_12_"), gate("_2_", "_12_")]
        with patch.object(mapping, "gates", side_effect=[full, short]):
            self.assertEqual(mapping.aliases("long", "short"), {"a": "_1_", "b": "_2_"})
        bad = [gate("_1_", "_12_"), gate("_2_", "_13_")]
        for left, right in [(full, bad), ([gate("a", "\\$x"), gate("b", "\\$y")], short)]:
            with self.subTest(right=right), patch.object(mapping, "gates", side_effect=[left, right]):
                with self.assertRaisesRegex(ValueError, "net renaming"):
                    mapping.aliases("long", "short")


if __name__ == "__main__":
    unittest.main()
