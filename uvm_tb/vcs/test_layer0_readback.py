"""Small in-memory fixtures for the Layer 0 readback auditor. No EDA needed."""
from hashlib import sha256
import json
import math
from pathlib import Path
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import layer0_readback as rb
else:
    import layer0_readback as rb


def fixture_words(w, a):
    """Reference emitter using scalar Python sums, signed 3-byte encoding."""
    words = []
    for k in range(0, w.shape[1], 64):
        for c in range(0, len(w), 64):
            for user in a:
                for side in (0, 32):
                    # Destination order 0..7 sees sources 7,0,1,2,3,4,5,6.
                    chunks = []
                    for column, offset in ((16, 48), (0, 0), (0, 16), (0, 32),
                                           (0, 48), (16, 0), (16, 16), (16, 32)):
                        lanes = []
                        first = c + side + column
                        for row in w[first:first+16]:
                            x = sum(int(i)*int(j) for i, j in
                                    zip(row[k+offset:k+offset+16], user[k+offset:k+offset+16]))
                            lanes.append(x.to_bytes(3, "little", signed=True))
                        chunks.append(lanes)
                    for b in range(3):
                        words.extend(bytes(lane[b] for lane in reversed(chunk)).hex()
                                     for chunk in chunks)
    return words


def fixture_imem(waves):
    """Hand-encoded VXM at cycle 2, NIM at 6, same final HALT on all chips."""
    rows = []
    for c in range(8):
        for sl in (0, 3):
            start = 2 if sl else 6
            program = [(1 << 136) | ((start-1) << 72)]
            for event in range(waves):
                if sl:
                    imm = (0x100, 0x520, 0x540, 0x700, 0x720, 0x740)[event % 6]
                    ins = (9 << 124) | (7 << 112) | (17 << 107) | (7 << 96) | (imm << 16)
                else:
                    ins = (1 << 116) | (19 << 107) | (((c+1) % 8) << 16)
                program.append(ins)
            program += [(1 << 136) | ((24-start) << 72), 6 << 136]
            for pc, ins in enumerate(program):
                rows.append(f"{c} {sl} {pc} {(sl << 140) | ins:036x}")
    return rows


class ReadbackTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Two C tiles, two K tiles, last K tile has one real column.
        cls.w = (np.arange(128*65).reshape(128, 65)*61 % 251) - 125
        cls.a = (np.arange(4*65).reshape(4, 65)*13 % 249) - 124
        cls.w[:, 0], cls.a[:, 0] = 127, -127
        cls.w[0, :16], cls.a[0, :16] = 127, -127
        cls.w[1, :16] = -127
        cls.words = fixture_words(cls.w, cls.a)
        cls.times = list(range(21, 21+len(cls.words)//8))
        cls.imem = fixture_imem(len(cls.times))
        cls.counts = len(cls.imem), 1, len(cls.times)+26

    def logs(self, words=None, seed=9901, tag="case"):
        golden = []
        sim = [f"/suite/simv +UVM_TESTNAME=prog_test +ntb_random_seed={seed} +MODE_DIR=/suite/{tag}"]
        for i, word in enumerate(words if words is not None else self.words):
            cyc, chip = self.times[i//8], i % 8
            golden.append(f"{cyc} {chip} {word}")
            sim.append(f"READBACK cyc={cyc} chip={chip} data={word}")
        n, s, t = self.counts
        sim.extend([f"UVM_INFO tb.sv(265) @ 10: test [NEW_UVM_PASS] imem={n} sram={s} "
                    f"cycles={t} readbacks={len(golden)} crc_recovered=0",
                    "UVM_ERROR :    0", "UVM_FATAL :    0", "[NEW_UVM_PASS] 1"])
        return sim, golden

    def parse(self, sim, gold):
        return rb.receipts("\n".join(sim), gold, self.times, self.counts, 9901, "case")

    def test_signed_extremes_two_tile_axes_and_padding(self):
        self.assertEqual(rb.schedule(self.imem, 16), (self.times, self.counts[-1]))
        data = self.parse(*self.logs())
        y = rb.reconstruct(data, self.w, self.a)
        np.testing.assert_array_equal(y, self.a @ self.w.T)
        self.assertEqual(y.dtype, np.int64)

    def test_imem_mutations(self):
        for row, mask in ((0, 1 << 72), (1, 1 << 16), (1, 1 << 107),
                          (len(self.imem)//16+1, 1 << 21), (-1, 1 << 136)):
            with self.subTest(row=row, mask=mask):
                bad = self.imem.copy()
                prefix, word = bad[row].rsplit(" ", 1)
                bad[row] = f"{prefix} {int(word, 16) ^ mask:036x}"
                with self.assertRaises(ValueError):
                    rb.schedule(bad, 16)

    def test_bad_log_or_counter(self):
        sim, gold = self.logs()
        for index, before, after in (
                (0, "9901", "9902"), (0, "/case", "/other"), (1, "chip=0", "chip=1"),
                (1, "cyc=21", "cyc=22"), (1, "data=", "data=0"), (-3, "0", "1"),
                (-4, "crc_recovered=0", "crc_recovered=8"), (-4, "cycles=", "cycles=1"),
                (-4, "readbacks=", "readbacks=1"), (-4, "imem=", "imem=1")):
            with self.subTest(before=before):
                bad = sim.copy()
                bad[index] = bad[index].replace(before, after)
                with self.assertRaises(ValueError):
                    self.parse(bad, gold)
        for suffix in ("X", "z", "0" if sim[1][-1] != "0" else "1"):
            with self.assertRaises(ValueError):
                self.parse([sim[0], sim[1][:-1]+suffix, *sim[2:]], gold)
        for bad in (sim[:1]+sim[2:], sim+[sim[1]], sim+[sim[-4]], sim+["Assertion check failed"]):
            with self.assertRaises(ValueError):
                self.parse(bad, gold)
        with self.assertRaises(ValueError):
            self.parse(sim, gold[:-1])

    def test_joint_time_shift(self):
        sim, gold = self.logs()
        for i in range(8):
            sim[i+1] = sim[i+1].replace("cyc=21", "cyc=20")
            gold[i] = "20" + gold[i][2:]
        with self.assertRaisesRegex(ValueError, "time"):
            self.parse(sim, gold)

    def test_joint_data_mutations(self):
        # Identical damage in expected_readback.txt and sim.log. A full
        # projection-only check would miss the opposite shard errors.
        for fault in ("lane", "plane", "cancel", "padding"):
            words = self.words.copy()
            if fault == "lane":
                words[1] = words[1][:-4] + words[1][-2:] + words[1][-4:-2]
            elif fault == "plane":
                words[1], words[17] = words[17], words[1]
            elif fault == "cancel":
                for dst, delta in ((1, 1), (2, -1)):
                    idx = [dst, dst+8, dst+16]
                    value = sum(int(words[i][-2:], 16) << (8*j) for j, i in enumerate(idx))
                    for j, i in enumerate(idx):
                        words[i] = words[i][:-2] + f"{((value+delta) >> (8*j)) & 255:02x}"
            else:
                words[-1] = "01" + words[-1][2:]
            with self.subTest(fault=fault):
                data = self.parse(*self.logs(words))
                with self.assertRaisesRegex(ValueError, "partial dot mismatch"):
                    rb.reconstruct(data, self.w, self.a)

    def test_separate_overlay_scales(self):
        builds = Path("/suite")
        inputs = {}
        suite = (("sample", 9901, "first", 65), ("sample", 9902, "second", 130))
        for number, (_, seed, tag, _) in enumerate(suite, 1):
            sim, gold = self.logs(seed=seed, tag=tag)
            inputs[builds / f"{number:02d}_prog_test_{seed}" / "sim.log"] = "\n".join(sim).encode()
            mode = builds / tag
            inputs[mode / "imem_load.txt"] = "\n".join(self.imem).encode()
            inputs[mode / "sram_init.txt"] = b"0 0 0 0 00000000000000000000000000000000\n"
            inputs[mode / "expected_readback.txt"] = "\n".join(gold).encode()
            stats = dict(name=tag, tiles=4, ii_planes=1, use_dual_mxm=True,
                         total_cycles=self.counts[-1], expected_commit_events=len(gold))
            inputs[mode / "compile_report.json"] = json.dumps({"stats": stats}).encode()
        w = np.hstack((self.w, 2*self.w))
        a = np.hstack((self.a, 4*self.a))
        with patch.object(rb, "CASES", {"sample": (130, 128, 130, 0)}), \
                patch.object(rb, "SUITES", (suite, ())), \
                patch.object(rb, "unpack", return_value=(w, a, (130, 130))), \
                patch.object(Path, "read_bytes", lambda p: inputs[p]):
            result = rb.audit(None, "test", builds, builds)
        model = result["models"]["sample"]
        self.assertTrue(model["full_k"])
        self.assertEqual(result["totals"]["partial_dots"], 2*4*128*8)
        self.assertEqual(model["max_abs_error"], 0)
        y = (9*(self.a @ self.w.T)).astype("<f8")
        self.assertEqual(model["dequant_f64_sha256"], sha256(y.tobytes()).hexdigest())

    def test_rounding_and_precision(self):
        q, scale = rb.quantize(np.array([[127.0, -2.5, 0.5, 1.5]]))
        np.testing.assert_array_equal(q, [[127, -2, 0, 2]])
        self.assertEqual(scale[0], 1.0)
        metrics = rb.accuracy(np.eye(2), np.array([[3, 4]]), np.array([[3, 0]]))
        self.assertAlmostEqual(metrics["cosine"], 0.6)
        self.assertAlmostEqual(metrics["sqnr_db"], 10*math.log10(25/16))


if __name__ == "__main__":
    unittest.main()
