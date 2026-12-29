"""Check the emitted words independently of the RTL issue/retirement monitors."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
from compiler.groq_deterministic_compiler import GroqVliwInstr
from compiler.groq_native_layer import assemble, banked_image
from uvm_tb.vcs.native_layer.receipt import unpack_banks


class NativeImage(unittest.TestCase):
    def test_windows(self):
        for start, stop in [(0,16), (0,15), (15,16), (0,1), (5,8)]:
            with self.subTest(start=start,stop=stop):
                code = assemble(start,stop)
                reads, stores, exp, mix, rms, gate, rope, tiles, outs = (0,)*9
                for bundle in code:
                    decoded = [GroqVliwInstr.unpack144(w.pack144()) for w in bundle]
                    self.assertEqual(decoded, bundle)
                    for i, w in enumerate(decoded):
                        self.assertNotEqual(w.prec_mode, 15)
                        self.assertEqual(w.imm16, 0)
                        if not w.is_nop():
                            self.assertEqual(i,w.target_slice)
                    mw, sx, vx, mx, me = [decoded[n] for n in (1,2,3,4,7)]
                    if decoded[0].icu_op:
                        self.assertTrue(all(w.icu_op == decoded[0].icu_op for w in decoded))
                        self.assertIn(decoded[0].icu_op, (1,6))
                    if vx.vxm_op:
                        self.assertEqual((mw.mem_op,me.mem_op,vx.prec_mode),(1,3,8))
                        self.assertEqual((mw.dst_stream,sx.src_stream_a,sx.dst_stream,
                                          vx.src_stream_a,vx.dst_stream,me.src_stream_a),
                                         (2,2,3,3,4,4))
                        if vx.vxm_op == 3:
                            self.assertEqual((sx.sxm_op,sx.sxm_shift_amt),(12,1))
                            rope += 1
                        else:
                            self.assertEqual(sx.sxm_op,1)
                        exp += vx.vxm_op == 7
                        rms += vx.vxm_op == 6
                        gate += vx.vxm_op == 8
                        mix += vx.vxm_op == 2
                    if mx.mxm_op:
                        self.assertEqual(mx.mxm_op,4)
                        self.assertEqual(mw.mem_base_addr & 31,tiles%23)
                        tiles += 1
                    if mw.mem_op == 1 and mw.mem_base_addr>>12 == 3:
                        self.assertLessEqual(mw.mem_base_addr & 31, (mw.mem_base_addr>>5)&15)
                        reads += 1
                    stores += me.mem_op == 3 and me.mem_base_addr>>12 == 3
                    outs += me.mem_op == 2
                rows = stop-start
                self.assertEqual((exp,mix,rms,gate,rope),(40*rows,320*rows,40*rows,55*rows,30*rows))
                self.assertEqual((reads,stores,tiles,outs),
                                 (40*sum(range(start+1,stop+1)),20*rows,115,16*rows))
                self.assertTrue(all(w.icu_op == 6 for w in code[-1]))

    def test_attention_hazards(self):
        # Reconstruct the issue clock from words, independent of assemble().
        # Matrix stalls are outside the attention interval. Absolute clocks
        # are conservative there. Compare reads to the *end* of a write edge.
        for first, stop in ((0, 16), (0, 1), (15, 16)):
            cycle = 0
            score_at = mass_at = den_read = value_read = context_at = -1
            exp_key = score_key = None
            overlaps = barriers = 0
            for row in assemble(first, stop):
                mw, vx = row[1], row[3]
                key = (mw.mem_base_addr >> 5 & 127, mw.mem_stride)
                if vx.vxm_op and mw.mem_base_addr >> 12 == 3:
                    if mw.mem_base_addr & 31 == 0:
                        # Values from the next KV read reach the array at +1.
                        self.assertGreater(cycle + 1, value_read)
                        overlaps += cycle <= context_at
                    score_at, score_key = cycle + 3, key
                elif vx.vxm_op == 7:
                    self.assertEqual(key, score_key)
                    self.assertGreater(cycle + 1, score_at)
                    self.assertGreater(cycle + 3, den_read)
                    mass_at, exp_key = cycle + 3, key
                elif vx.vxm_op == 2:
                    self.assertEqual(key, exp_key)
                    self.assertGreater(cycle, mass_at)
                    value_read, den_read, context_at = cycle, cycle + 3, cycle + 11
                if row[5].trace_tag & 255 == 5:
                    self.assertGreater(cycle, context_at)
                    barriers += 1
                cycle += 1 + row[0].nop_delay_cnt
            self.assertEqual((overlaps, barriers), (5*(8*(stop-first)-1), 5))

    def test_fused_issue(self):
        for window, rows, writes in [((0,16),18977,97187), ((0,15),17502,89660), ((15,16),1652,8312)]:
            code = assemble(*window)
            self.assertEqual(len(code), rows)
            self.assertEqual(sum(1 for b in code for i,w in enumerate(b) if not i or w.pack144()), writes)
            for bundle in code:
                command = {(w.icu_op, w.nop_delay_cnt) for w in bundle}
                self.assertEqual(len(command), 1)
                if bundle[0].icu_op == 1:
                    self.assertIn(bundle[0].nop_delay_cnt, (2,3,4,8,11))
                    self.assertTrue(bundle[3].vxm_op)

    def test_reduction_dependencies(self):
        for first, stop in ((0,1),(13,15),(7,10),(0,16),(15,16)):
            root, peak, embed = {}, {}, {}
            clock = 0
            for b in assemble(first,stop):
                src, dst = b[1].mem_base_addr, b[7].mem_base_addr
                row, vec = (src >> 5) & 15, src & 31
                if b[3].vxm_op:
                    if src >> 12 == 6:
                        embed[row,vec] = clock + 3
                    if dst >> 12 == 15:
                        self.assertGreater(clock, embed[row,vec])
                        if vec == 3:
                            root[row] = clock + 11
                    if b[3].vxm_op == 6:
                        self.assertGreater(clock + 3, root[row])
                    if dst >> 12 == 8:
                        peak[row] = clock + 3
                    if dst >> 12 == 9:
                        self.assertGreater(clock + 3, peak[row])
                clock += 1 + b[0].nop_delay_cnt

    def test_invalid_ranges(self):
        for a,b in [(-1,1), (0,0), (2,1), (15,17)]:
            with self.assertRaises(ValueError):
                assemble(a,b)

    def test_cfg_reversible(self):
        words = [f"{i:032x}" for i in range(25437)]
        ramp = [f"{i:08x}" for i in range(1025)] + ["00000000"]*3
        for layer in range(5):
            start = 3449*layer + 3192
            words[start:start+257] = ["".join(ramp[i:i+4][::-1]) for i in range(0,1028,4)]
        image = banked_image(words)
        self.assertEqual(unpack_banks(image),words)
        self.assertEqual(int(image[-1],16),1024)
        words[3192] = "0"*32
        with self.assertRaises(ValueError):
            banked_image(words)
        image[24575] = "1"*32
        with self.assertRaises(ValueError):
            unpack_banks(image)

    def test_no_legacy_top(self):
        path = Path(__file__).resolve().parent
        dut = (path/"dut.f").read_text().splitlines()
        self.assertEqual(dut, (path/"sources.f").read_text().splitlines()[:-1])
        self.assertNotIn("rtl/groq_vliw_layer.sv",dut)
        self.assertNotIn("rtl/groq_story_layer.sv",dut)


if __name__ == "__main__":
    unittest.main()
