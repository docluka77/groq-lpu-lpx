"""Check the assembler for every nonempty absolute window, without simulating RTL."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
from compiler.groq_deterministic_compiler import GroqVliwInstr
from compiler.groq_full_layer import compile_range
from compiler.groq_linear_vliw import linear_image


class TestProgram(unittest.TestCase):
    def test_images(self):
        words = linear_image()
        self.assertEqual(len(words), 2048)
        self.assertEqual(sum(not op.is_nop() for op in words), 368)
        for i, op in enumerate(words):
            self.assertEqual(GroqVliwInstr.unpack144(op.pack144()), op)
            if not op.is_nop():
                self.assertEqual(op.target_slice, i % 8)
        # Decode the raw fields rather than looking at compiler op names.
        for first in range(16):
            for stop in range(first + 1, 17):
                with self.subTest(first=first, stop=stop):
                    code = compile_range(first, stop)
                    self.assertEqual(len(code), 117 + 176 * (stop-first))
                    self.assertLessEqual(len(code), 4096)
                    decoded = [GroqVliwInstr.unpack144(x.pack144()) for x in code]
                    self.assertEqual(decoded, code)
                    self.assertEqual((code[0].imm16, code[0].src_stream_a, code[0].vec_length),
                                     (1, first, stop))
                    self.assertEqual(code[-1].imm16, 13)
                    self.assertTrue(all(x.target_slice == 5 and x.prec_mode == 15 for x in code))
                    for layer in range(5):
                        ops = [x for x in code if x.trace_tag == layer]
                        self.assertEqual([x.sync_mask for x in ops if x.sync_mask], list(range(1, 13)))
                        tiles = [x for x in ops if x.imm16 == 5]
                        self.assertEqual([x.mem_base_addr for x in tiles], list(range(23)))
                        self.assertEqual([(x.mem_stride, x.sxm_shift_amt) for x in tiles if x.dst_stream == 3],
                                         [(k, col) for k in range(3) for col in range(2)])
                        self.assertEqual([x.src_stream_a for x in ops if x.imm16 == 7], list(range(first, stop)))
                        self.assertEqual([(x.src_stream_a, x.src_stream_b, x.imm16) for x in ops
                                          if x.imm16 in (8, 9, 10)],
                                         [(r, h, op) for r in range(first, stop)
                                          for h in range(8) for op in (8, 9, 10)])

    def test_invalid_windows(self):
        for first, stop in [(-1, 1), (0, 0), (2, 1), (15, 17), (16, 17)]:
            with self.assertRaises(ValueError):
                compile_range(first, stop)


if __name__ == "__main__":
    unittest.main()
