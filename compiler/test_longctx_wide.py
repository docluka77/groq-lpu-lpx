"""Check the wide-product Split-KV schedule from packed instructions."""
import argparse
from pathlib import Path
import sys
import unittest

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from compiler.groq_longctx_compiler import _rescale, compile_splitkv_systolic_flash_attention


def expand(words, sl):
    """Expand packed ICU controls and retain the issue time of every operation."""
    events = {}
    counters = [0, 0]
    starts = [0, 0]
    t = pc = 0
    while 0 <= pc < len(words) and t < 65536:
        w = words[pc]
        icu = (w >> 136) & 15
        arg = (w >> 72) & 65535
        imm = (w >> 16) & 65535
        slot = (w >> 88) & 1
        if w >> 140 != sl:
            raise ValueError("slice mismatch")
        if (w >> 116) & 0xfffff:
            events[t] = w
        pc += 1
        if icu == 6:
            if any(counters) or pc != len(words):
                raise ValueError("early halt")
            return events, t + 1
        if icu == 1:
            t += arg
        elif icu == 7:
            counters[slot] = arg
            starts[slot] = imm or pc
        elif icu == 8:
            counters[slot] -= 1
            if counters[slot] < 0:
                raise ValueError("loop underflow")
            if counters[slot]:
                pc = starts[slot] if w >> 89 & 1 or not imm else imm
        elif icu != 0:
            raise ValueError("unexpected ICU operation")
        t += 1
    raise ValueError("bad pc or missing halt")


def check(words, zeros, blocks, chip, carry):
    # Hardware order is one update per tile after the first, two per
    # destination at each binary tree level and two at the relay.
    ops = [(7, 5, 8)] * (blocks - 1)
    for group in (2, 4, 8):
        if chip % group == 0:
            ops.extend([(13, 5, 15), (14, 11, 16)])
    if chip == 0 and carry:
        ops.extend([(13, 5, 15), (14, 19, 16)])
    if zeros != [0]:
        raise ValueError("missing, stale or duplicate zero vector")
    streams = [expand(words[side], side) for side in (1, 2, 3, 4)]
    if len({length for _, length in streams}) != 1:
        raise ValueError("inconsistent halt")
    mem, sxm, vxm, mxm = [events for events, _ in streams]
    muls = [t for t, op in vxm.items() if op >> 124 & 15 == 2]
    loads = [t for t, op in mxm.items() if op >> 120 & 15 == 7]
    if len(muls) != len(ops) or loads != [t + 1 for t in muls]:
        raise ValueError("missing or mistimed preload")

    def require(events, clock, expected):
        # Disregard only the ICU loop fields and trace tag. Compare all
        # vector opcodes, precision, stream IDs, direction, address and shift.
        op = events.get(clock, 0)
        mask = ((1 << 136) - 1) ^ (65535 | (((1 << 24) - 1) << 72))
        if (op ^ expected) & mask:
            raise ValueError(f"unexpected instruction at {clock} on chip {chip}")

    def read(bank, row, sid):
        return (1 << 132) | (sid << 97) | (bank << 66) | (row << 56)

    for t, (alpha, src, dst) in zip(muls, ops):
        require(mem, t-4, read(2, alpha, 4))
        require(mem, t-3, read(2, src, 4))
        require(mem, t-2, read(1, 1, 2))
        require(sxm, t-2, (1 << 128) | (4 << 107) | (5 << 97))
        require(vxm, t, (2 << 124) | (4 << 107) | (5 << 102) | (13 << 96))
        require(mxm, t+1, 7 << 120)
        require(mxm, t+2, (4 << 120) | (2 << 107) | (3 << 96))
        require(vxm, t+5, (9 << 124) | (3 << 112) | (17 << 107) | (13 << 96) | (0x140 << 16))
        require(mem, t+8, (4 << 132) | (22 << 107) | (2 << 66) | (dst << 56))
    return len(muls)


def inspect(path):
    import json
    stats = json.loads((path / "compile_report.json").read_text())["stats"]
    if stats.get("wide_product") is not True:
        raise ValueError("expected a wide-product fixture")
    programs = [{s: [] for s in (1, 2, 3, 4)} for _ in range(8)]
    for line in (path / "imem_load.txt").read_text().splitlines():
        c, s, p, w = line.split()
        c, s, p = int(c), int(s), int(p)
        if s in programs[c]:
            if p != len(programs[c][s]) or p >= 1024 or len(w) != 36:
                raise ValueError("invalid IMEM load")
            programs[c][s].append(int(w, 16))
    zeros = [[] for _ in range(8)]
    for line in (path / "sram_init.txt").read_text().splitlines():
        c, e, b, row, word = line.split()
        if (e, b, row) == ("0", "1", "1"):
            zeros[int(c)].append(int(word, 16))
    return sum(check(programs[c], zeros[c], stats["context_len"] // 128, c,
                     stats["has_prev_pass_merge"]) for c in range(8))


class WideTest(unittest.TestCase):
    def test_signed_rescale(self):
        o = np.arange(-128, 128, dtype=np.int8)
        for alpha in range(5):
            a = np.full_like(o, alpha)
            exact = [round(int(n)*alpha/4) for n in o]
            narrow = [round(min(127, max(-128, int(n)*alpha))/4) for n in o]
            np.testing.assert_array_equal(_rescale(o, a, True), exact)
            np.testing.assert_array_equal(_rescale(o, a, False), narrow)

    def test_preserved_state(self):
        q = np.zeros(16, dtype=np.int8)
        k = np.zeros((256, 16), dtype=np.int8)
        v = np.zeros_like(k)
        v[:16] = np.arange(-8, 8, dtype=np.int8)
        binary = compile_splitkv_systolic_flash_attention("wide", q, k, v, wide_product=True)
        self.assertEqual(binary.stats["final_global_out"], [round(127*n/8) for n in range(-8, 8)])
        words = {s: [int(i.to_hex36(), 16) for i in binary.compressed_imem[0][s]]
                 for s in (1, 2, 3, 4)}
        self.assertEqual(check(words, [0], 2, 0, False), 7)
        for bad in ([], [0, 0], [1]):
            with self.assertRaisesRegex(ValueError, "zero vector"):
                check(words, bad, 2, 0, False)
        for side, shift, opcode, bit in ((4, 120, 7, 120), (3, 124, 2, 107)):
            i = next(i for i, w in enumerate(words[side]) if (w >> shift & 15) == opcode)
            damaged = {k: v.copy() for k, v in words.items()}
            damaged[side][i] ^= 1 << bit
            with self.assertRaises(ValueError):
                check(damaged, [0], 2, 0, False)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", type=Path, nargs="*")
    args = parser.parse_args()
    if args.cases:
        count = sum(inspect(case) for case in args.cases)
        print(f"WIDE_SCHEDULE_PASS cases={len(args.cases)} rescales={count}")
    else:
        unittest.main(argv=[sys.argv[0]])
