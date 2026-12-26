#!/usr/bin/env python3
"""Replay packed MEM instructions against the requested Split-KV tensor layout.

Run from the repository root with python3 -B compiler/test_longctx_bounds.py
or add --all for all 128 resident lengths in both scheduling modes. This
checks addressing and preload contents, not attention arithmetic or RTL.
"""

from __future__ import annotations

import argparse
from pathlib import Path
import sys

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from compiler.groq_longctx_compiler import compile_splitkv_systolic_flash_attention


# The first tile has its own schedule. Subsequent groups can contain up to
# fifteen tiles and must stop at a bank boundary. Exercise single-tile tails
# and outer loops on both sides of the transition, plus the VCS regressions.
BOUNDARIES = (1, 2, 3, 4, 8, 15, 16, 17, 18, 32, 63, 64, 65, 66, 78, 79, 80, 81, 127, 128)
MODES = ("tiled_kt", "sxm_dynamic")
MEM_W, MEM_E = 1, 7
NOP, DELAY, HALT, LOOP_SET, LOOP_DEC = 0, 1, 6, 7, 8
RD_E, RD_W, WR_E, WR_W, CFG = 1, 2, 3, 4, 5


def replay(words, chip, side, mode, expected_rows, cycles):
    """Decode only the ICU and MEM subset emitted by this kernel.

    No use of the compiler's unrolled table, segments, AGU simulator, or
    field unpacker. An instruction may both read a row and close a loop.
    """
    pc = clock = 0
    counts = [0, 0]
    targets = [0, 0]
    remaining = row = bank_cfg = 0
    read_cycles = []
    checkpoint = None
    read_op = RD_E if side == MEM_W else RD_W
    stream = 3 if side == MEM_W and mode == "tiled_kt" else 4
    has_checkpoint = side == MEM_E and chip in (1, 2)

    def fail(reason):
        raise AssertionError(f"chip={chip} slice={side} pc={pc} cycle={clock}: {reason}")

    # A bad branch must not hang the test, even if the reported length is wrong.
    while 0 <= pc < len(words) and clock < 65536:
        word = words[pc]
        if word >> 140 != side:
            fail("wrong slice")
        icu = (word >> 136) & 15
        op = (word >> 132) & 15
        slot = (word >> 88) & 1
        count = (word >> 72) & 0xffff
        imm = (word >> 16) & 0xffff
        bank = (word >> 66) & 3
        addr = (word >> 56) & 1023
        dst = (word >> 97) & 31
        west = (word >> 96) & 1

        if op == CFG:
            if remaining:
                fail("AGU reconfigured before completion")
            bank_cfg, row = bank, addr
            remaining = (word >> 40) & 255
            stride = (word >> 48) & 255
            if imm & 3 or stride != 1 or not remaining or row + remaining > 1024:
                fail("invalid linear descriptor or row wrap")
        elif op in (RD_E, RD_W):
            if imm & 4:
                if not remaining or bank != bank_cfg:
                    fail("inactive AGU or wrong read bank")
                addr = row
                row += 1
                remaining -= 1
            if bank in (0, 3):
                # The two final readbacks reuse V storage after all KV reads.
                if (has_checkpoint and checkpoint == clock - 1 and
                        (op, bank, addr, dst, west) == (RD_W, 0, 0, 15, 1) and not imm & 4):
                    checkpoint = -1
                else:
                    n = len(read_cycles)
                    if n >= len(expected_rows):
                        fail(f"extra KV read bank={bank} row={addr}")
                    if (bank, addr) != expected_rows[n]:
                        fail(f"KV row {n} got {(bank, addr)} expected {expected_rows[n]}")
                    if (op, dst, west) != (read_op, stream, int(side == MEM_E)):
                        fail("wrong KV stream")
                    if n % 16 and read_cycles[-1] + 1 != clock:
                        fail("gap inside a 16-row burst")
                    read_cycles.append(clock)
        elif op in (WR_E, WR_W):
            if bank in (0, 3):
                if not (has_checkpoint and checkpoint is None and
                        len(read_cycles) == len(expected_rows) and
                        (op, bank, addr) == (WR_E, 0, 0) and not imm & 8):
                    fail("unexpected overwrite of KV storage")
                checkpoint = clock
        elif op != 0:
            fail(f"unhandled MEM opcode {op}")

        next_pc = pc + 1
        if icu == HALT:
            if remaining or any(counts) or len(read_cycles) != len(expected_rows):
                fail(f"incomplete traversal: {len(read_cycles)}/{len(expected_rows)} rows")
            if has_checkpoint and checkpoint != -1:
                fail("missing checkpoint write/read pair")
            if clock + 1 != cycles:
                fail(f"HALT at {clock + 1}, binary reports {cycles} cycles")
            return read_cycles
        if icu == DELAY:
            clock += count
        elif icu == LOOP_SET:
            counts[slot] = count
            targets[slot] = imm or next_pc
        elif icu == LOOP_DEC:
            if not counts[slot]:
                fail("loop counter underflow")
            counts[slot] -= 1
            if counts[slot]:
                next_pc = targets[slot] if ((word >> 89) & 1 or not imm) else imm
        elif icu != NOP:
            fail(f"unhandled ICU opcode {icu}")
        pc = next_pc
        clock += 1
    fail("PC out of range or replay watchdog expired")


def negative_controls(words, mode, expected_rows, cycles):
    """Mutate copies of the four-block fixture. The emitted binary stays intact."""
    def rejected(corrupted, reason):
        try:
            replay(corrupted, 0, MEM_W, mode, expected_rows, cycles)
        except AssertionError as error:
            if reason in str(error):
                return
            raise
        raise AssertionError(f"undetected mutation: {reason}")

    cfg = next(i for i, w in enumerate(words)
               if (w >> 132) & 15 == CFG and (w >> 56) & 1023 == 16)
    outer = next(i for i, w in enumerate(words)
                 if (w >> 136) & 15 == LOOP_SET and (w >> 88) & 1)
    # Reproduce the original L=512 bug: a full 15-tile group after tile 0.
    overrun = words.copy()
    overrun[cfg] = (overrun[cfg] & ~(255 << 40)) | (240 << 40)
    overrun[outer] = (overrun[outer] & ~(65535 << 72)) | (15 << 72)
    rejected(overrun, "extra KV read bank=3 row=64")

    alias = words.copy()
    alias[cfg] ^= 16 << 56  # reread tile zero without going out of bounds
    rejected(alias, "KV row 16 got (3, 0)")

    short = words.copy()
    short[cfg] = (short[cfg] & ~(255 << 40)) | (32 << 40)
    rejected(short, "inactive AGU")
    return 3


def check_case(blocks, mode):
    length = 128 * blocks
    rng = np.random.default_rng(0x5A00 + blocks)
    q = rng.integers(-8, 9, 16, dtype=np.int8)
    k = rng.integers(-8, 9, (length, 16), dtype=np.int8)
    v = rng.integers(-6, 7, (length, 16), dtype=np.int8)
    binary = compile_splitkv_systolic_flash_attention(f"bounds_{mode}_{length}", q, k, v, mode=mode)

    # Derive the physical row sequence from tensor dimensions alone. The
    # compiler's own compression checker can agree with an overlong schedule.
    rows = length // 8
    expected_rows = [(3 if i < 1024 else 0, i % 1024) for i in range(rows)]
    expected_keys = set(expected_rows)
    k_tiles = k.reshape(8, -1, 16, 16)
    if mode == "tiled_kt":
        k_tiles = k_tiles.swapaxes(2, 3)
    reference = {MEM_W: k_tiles.reshape(8, rows, 16), MEM_E: v.reshape(8, rows, 16)}
    timing = None
    negatives = 0
    for chip in range(8):
        for side, init in ((MEM_W, binary.mem_w_init), (MEM_E, binary.mem_e_init)):
            loaded = init[chip]
            if {key for key in loaded if key[0] in (0, 3)} != expected_keys:
                raise AssertionError(f"chip={chip} slice={side}: incorrect KV preload range")
            payload = np.stack([loaded[key] for key in expected_rows])
            if not np.array_equal(payload, reference[side][chip]):
                raise AssertionError(f"chip={chip} slice={side}: incorrect KV preload layout")
            words = [int(ins.to_hex36(), 16) for ins in binary.compressed_imem[chip][side]]
            if len(words) > 1024:
                raise AssertionError(f"chip={chip} slice={side}: IMEM overflow")
            times = replay(words, chip, side, mode, expected_rows, binary.total_cycles)
            if timing is not None and timing != times:
                raise AssertionError(f"chip={chip} slice={side}: asynchronous KV read schedule")
            timing = times
            if blocks == 4 and chip == 0 and side == MEM_W:
                negatives += negative_controls(words, mode, expected_rows, binary.total_cycles)
    return negatives


def run(lengths):
    cases = negatives = 0
    for blocks in lengths:
        for mode in MODES:
            try:
                negatives += check_case(blocks, mode)
            except Exception as error:
                raise AssertionError(f"{mode} blocks={blocks} L={blocks * 128}: {error}") from error
            cases += 1
        print(f"checked blocks={blocks} L={128 * blocks} modes={len(MODES)}", flush=True)
    if negatives != 6:
        raise AssertionError(f"expected six detected mutations, got {negatives}")
    print(f"LONGCTX_BOUNDS_PASS cases={cases} mem_programs={cases * 16} mutations={negatives}")


def test_longctx_bounds():
    run(BOUNDARIES)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--all", action="store_true", help="compile and replay every resident length")
    args = parser.parse_args()
    run(range(1, 129) if args.all else BOUNDARIES)
