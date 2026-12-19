"""Check exact .gasm round trips. Run from the project root with Python 3."""
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compiler.groq_assembler import (SXM_OP_MAP, VXM_OP_MAP, assemble, disassemble_program,
                                     pack_dual_mem_fields, unpack_dual_mem_fields)
from compiler.groq_deterministic_compiler import GroqVliwInstr


def packed(program):
    return {(chip, sl): [ins.pack144() for ins in words]
            for chip, slices in program.imem.items() for sl, words in slices.items() if words}


def roundtrip(source):
    original = assemble(source)
    text = disassemble_program(original.imem)
    restored = assemble(text)
    assert packed(original) == packed(restored), (source, text)


def test_fields():
    rng = random.Random(20261219)
    for word in [1 << i for i in range(144)] + [rng.getrandbits(144) for _ in range(10000)]:
        assert GroqVliwInstr.unpack144(word).pack144() == word
    for bank in range(4):
        for addr in range(1024):
            fields = (bank, addr, 3 - bank, 1023 - addr)
            assert unpack_dual_mem_fields(*pack_dual_mem_fields(*fields)) == fields


def test_loop_control():
    for chip in range(8):
        for slot in (0, 1):
            for count in (1, 2, 3, 255, 256, 1023, 65535):
                for target in ("", " target=0", " target=2", " target=511"):
                    roundtrip(f".chip {chip}\n.slice ICU\nLOOP_SET slot={slot} count={count}{target}\n"
                              f"NOP\nLOOP_DEC slot={slot}{target}\nHALT\n")


def test_functional_loops():
    mem = ["READ_E bank=3 addr=1023 stride=13 len=255 agu=1",
           "READ_W dst=9 stride=255 len=7", "WRITE_W src=17 agu=1", "WRITE_E src=20",
           "RW_DUAL src=21 wbank=0 waddr=1 rbank=3 raddr=1023 dst=15 dir=W",
           "STRIDE_CFG stride=2 count=9 mode=3", "BANK_SLEEP mask=5"]
    mxm = ["LOAD_W_B0 auto_row=1 src=9", "LOAD_W_B1 row=15", "SWAP_W",
           "EXEC src=23 dst=9 dir=E", "ACCUM_CLEAR", "ACCUM_PRELOAD", "ACCUM_FLUSH"]
    cases = {"MEM_W": mem, "MEM_E": mem, "MXM_W": mxm, "MXM_E": mxm,
             "SXM": [op+" src=23 dst=3 shift=4 dir=W lane=7 mask=3 tidx=1" for op in SXM_OP_MAP],
             "VXM": [op+" src_a=23 src_b=7 src_c=4 shift=2 acc=E" for op in VXM_OP_MAP],
             "NIM": ["SEND src=31 dst_chip=6", "RECV dst=9", "REALSYNC_PING",
                     "FORWARD", "ALLREDUCE_ADD", "DESKEW_CAL", "LOOPBACK"]}
    for name, ops in cases.items():
        for op in ops:
            for prec in ("INT8", "BF16", "INT4", "INT8_RNE"):
                for slot in ("", " loop_dec=0", " loop_dec=1"):
                    roundtrip(f".chip 7\n.slice {name}\n{op} prec={prec}{slot} tag=65535\n")
    print("Functional cases", sum(map(len, cases.values())) * 12)


if __name__ == "__main__":
    test_fields()
    test_functional_loops()
    test_loop_control()
    print("GASM_ROUNDTRIP_PASS raw=10144 dual=4096 loops=448")
