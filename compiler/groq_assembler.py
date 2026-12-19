#!/usr/bin/env python3
"""
Groq LPU / TSP / LPX 144-Bit Deterministic VLIW Assembler & Disassembler (.gasm <-> .hex).

Exact bit-level encoding matching `rtl/groq_pkg.sv` (`groq_vliw_instr_t`),
`rtl/groq_lpu_top.sv`, and `rtl/groq_icu_slice.sv`.

Assembly syntax example:
    .chip 0
    .slice MEM_W
      READ_E bank=0 addr=0 dst=2
      NOP_DELAY 3
    loop0:
      WRITE_W src=16 bank=1 addr=4
      HALT
"""
from __future__ import annotations

from dataclasses import dataclass
import re
from typing import Dict, List, Optional, Tuple

from compiler.groq_deterministic_compiler import (
    GroqVliwInstr,
    NUM_SLICES,
    SLICE_ICU,
    SLICE_MEM_E,
    SLICE_MEM_W,
    SLICE_MXM_E,
    SLICE_MXM_W,
    SLICE_NIM,
    SLICE_SXM,
    SLICE_VXM,
    RTL_ICU_HALT,
    RTL_ICU_JUMP_IMM,
    RTL_ICU_NOP,
    RTL_ICU_NOP_DELAY,
    RTL_ICU_NOTIFY,
    RTL_ICU_REALSYNC_ADJ,
    RTL_ICU_SYNC_BARRIER,
    RTL_MEM_BANK_SLEEP,
    RTL_MEM_NOP,
    RTL_MEM_READ_EAST,
    RTL_MEM_READ_WEST,
    RTL_MEM_STRIDE_CFG,
    RTL_MEM_WRITE_EAST,
    RTL_MEM_WRITE_WEST,
    RTL_MXM_ACCUM_CLEAR,
    RTL_MXM_ACCUM_FLUSH,
    RTL_MXM_ACCUM_PRELOAD,
    RTL_MXM_LOAD_WEIGHT_B0,
    RTL_MXM_LOAD_WEIGHT_B1,
    RTL_MXM_NOP,
    RTL_MXM_SWAP_WEIGHT,
    RTL_MXM_SYSTOLIC_EXEC,
    RTL_NIM_ALLREDUCE_ADD,
    RTL_NIM_DESKEW_CAL,
    RTL_NIM_LOOPBACK,
    RTL_NIM_NOP,
    RTL_NIM_REALSYNC_PING,
    RTL_NIM_ROUTE_BYPASS,
    RTL_NIM_RX_CHIP2CHIP,
    RTL_NIM_TX_CHIP2CHIP,
    RTL_PREC_BF16,
    RTL_PREC_FP16,
    RTL_PREC_FP32,
    RTL_PREC_FP8_E4M3,
    RTL_PREC_FP8_E5M2,
    RTL_PREC_INT4,
    RTL_PREC_INT8,
    RTL_SXM_BARREL_ROTATE,
    RTL_SXM_BIT_REVERSE,
    RTL_SXM_BROADCAST_LANE,
    RTL_SXM_BUTTERFLY_SWAP,
    RTL_SXM_INTERLEAVE,
    RTL_SXM_NOP,
    RTL_SXM_PASSTHROUGH,
    RTL_SXM_REVERSE,
    RTL_SXM_ROTATE_LEFT,
    RTL_SXM_ROTATE_RIGHT,
    RTL_SXM_TRANSPOSE_4X4,
    RTL_SXM_TRANSPOSE_LOAD,
    RTL_SXM_TRANSPOSE_READ,
    RTL_VXM_GELU_LUT,
    RTL_VXM_MAX_ELEM,
    RTL_VXM_MIN_ELEM,
    RTL_VXM_NOP,
    RTL_VXM_QUANT_CLIP,
    RTL_VXM_REDUCE_MAX,
    RTL_VXM_REDUCE_SUM,
    RTL_VXM_RELU,
    RTL_VXM_RMSNORM_RED,
    RTL_VXM_SILU_LUT,
    RTL_VXM_SOFTMAX_EXP,
    RTL_VXM_SUB,
    RTL_VXM_SWIGLU,
    RTL_VXM_VADD,
    RTL_VXM_VFMA,
    RTL_VXM_VMUL,
)

# Project ISA extensions matching updated rtl/groq_pkg.sv & rtl/groq_lpu_top.sv
RTL_MEM_RW_DUAL_BANK = 7
RTL_PREC_ACC_BYTE = 7
RTL_PREC_INT8_RNE = 3
RTL_ICU_LOOP_SET = 7
RTL_ICU_LOOP_DEC = 8

SLICE_STR_TO_ID = {
    "NIM": SLICE_NIM,
    "MEM_W": SLICE_MEM_W,
    "SXM": SLICE_SXM,
    "VXM": SLICE_VXM,
    "MXM_W": SLICE_MXM_W,
    "ICU": SLICE_ICU,
    "MXM_E": SLICE_MXM_E,
    "MEM_E": SLICE_MEM_E,
}
SLICE_ID_TO_STR = {v: k for k, v in SLICE_STR_TO_ID.items()}

PREC_STR_TO_ID = {
    "INT8": RTL_PREC_INT8,
    "FP8_E4M3": RTL_PREC_FP8_E4M3,
    "FP8_E5M2": RTL_PREC_FP8_E5M2,
    "FP16": RTL_PREC_FP16,
    "INT8_RNE": RTL_PREC_INT8_RNE,
    "BF16": RTL_PREC_BF16,
    "INT4": RTL_PREC_INT4,
    "FP32": RTL_PREC_FP32,
    "ACC_BYTE": RTL_PREC_ACC_BYTE,
}
PREC_ID_TO_STR = {
    RTL_PREC_INT8: "INT8",
    RTL_PREC_FP8_E4M3: "FP8_E4M3",
    RTL_PREC_FP8_E5M2: "FP8_E5M2",
    RTL_PREC_FP16: "FP16",
    RTL_PREC_BF16: "BF16",
    RTL_PREC_INT4: "INT4",
    RTL_PREC_FP32: "FP32",
    RTL_PREC_ACC_BYTE: "ACC_BYTE",
}

SXM_OP_MAP = {
    "PASS": RTL_SXM_PASSTHROUGH,
    "BARREL_ROTATE": RTL_SXM_BARREL_ROTATE,
    "TRANSPOSE_4X4": RTL_SXM_TRANSPOSE_4X4,
    "BIT_REVERSE": RTL_SXM_BIT_REVERSE,
    "BCAST": RTL_SXM_BROADCAST_LANE,
    "INTERLEAVE": RTL_SXM_INTERLEAVE,
    "ROTATE_L": RTL_SXM_ROTATE_LEFT,
    "ROTATE_R": RTL_SXM_ROTATE_RIGHT,
    "REVERSE": RTL_SXM_REVERSE,
    "TRANSPOSE_LOAD": RTL_SXM_TRANSPOSE_LOAD,
    "TRANSPOSE_READ": RTL_SXM_TRANSPOSE_READ,
    "BUTTERFLY": RTL_SXM_BUTTERFLY_SWAP,
}
SXM_ID_TO_NAME = {v: k for k, v in SXM_OP_MAP.items()}

VXM_OP_MAP = {
    "VADD": RTL_VXM_VADD,
    "VMUL": RTL_VXM_VMUL,
    "VFMA": RTL_VXM_VFMA,
    "SILU": RTL_VXM_SILU_LUT,
    "GELU": RTL_VXM_GELU_LUT,
    "RMSNORM": RTL_VXM_RMSNORM_RED,
    "SOFTMAX_EXP": RTL_VXM_SOFTMAX_EXP,
    "SWIGLU": RTL_VXM_SWIGLU,
    "QUANT_CLIP": RTL_VXM_QUANT_CLIP,
    "VSUB": RTL_VXM_SUB,
    "VMAX": RTL_VXM_MAX_ELEM,
    "VMIN": RTL_VXM_MIN_ELEM,
    "RELU": RTL_VXM_RELU,
    "REDUCE_SUM": RTL_VXM_REDUCE_SUM,
    "REDUCE_MAX": RTL_VXM_REDUCE_MAX,
}
VXM_ID_TO_NAME = {v: k for k, v in VXM_OP_MAP.items()}


def _parse_int(tok: str) -> int:
    return int(tok, 0)


def _parse_kv(tokens: List[str]) -> Tuple[List[str], Dict[str, str]]:
    pos: List[str] = []
    kv: Dict[str, str] = {}
    for tok in tokens:
        if "=" in tok:
            k, v = tok.split("=", 1)
            kv[k.lower()] = v
        else:
            pos.append(tok)
    return pos, kv


def pack_dual_mem_fields(wbank: int, waddr: int, rbank: int, raddr: int) -> Tuple[int, int, int]:
    """Encode dual-bank write + read addresses into (mem_base_addr, mem_stride, vec_length)."""
    mem_base_addr = GroqVliwInstr.pack_mem_addr(wbank, waddr)
    raddr10 = raddr & 0x3FF
    mem_stride = ((raddr10 >> 8) << 2) | (rbank & 0x3)
    vec_length = raddr10 & 0xFF
    return mem_base_addr, mem_stride, vec_length


def unpack_dual_mem_fields(mem_base_addr: int, mem_stride: int, vec_length: int) -> Tuple[int, int, int, int]:
    wbank, waddr = GroqVliwInstr.unpack_mem_addr(mem_base_addr)
    rbank = mem_stride & 0x3
    raddr = (((mem_stride >> 2) & 0x3) << 8) | (vec_length & 0xFF)
    return wbank, waddr, rbank, raddr


def encode_vxm_quant_imm(
    shift_or_plane: int = 0,
    use_accum_32b: bool = False,
    sel_mxm_e: bool = False,
    snap_only: bool = False,
    stream_c: int = 0,
) -> int:
    return (
        (stream_c & 0x1F)
        | ((shift_or_plane & 0x7) << 5)
        | ((1 if use_accum_32b else 0) << 8)
        | ((1 if sel_mxm_e else 0) << 9)
        | ((1 if snap_only else 0) << 10)
    )


@dataclass
class AssembledProgram:
    """Per-chip, per-slice assembled 144-bit instruction arrays."""
    num_chips: int
    imem: Dict[int, Dict[int, List[GroqVliwInstr]]]
    labels: Dict[Tuple[int, int], Dict[str, int]]


def assemble(source: str) -> AssembledProgram:
    """Two-pass assembler from Groq `.gasm` text to exact 144-bit `GroqVliwInstr` streams."""
    lines = source.splitlines()
    # Pass 1: collect statements and label PCs per (chip, slice)
    cur_chip = 0
    cur_slice = SLICE_ICU
    stmts: Dict[Tuple[int, int], List[Tuple[int, str]]] = {}
    labels: Dict[Tuple[int, int], Dict[str, int]] = {}
    max_chip = 0

    for lineno, raw in enumerate(lines, 1):
        code = raw.split(";", 1)[0].split("#", 1)[0].split("//", 1)[0].strip()
        if not code:
            continue
        if code.startswith(".chip"):
            parts = code.split()
            cur_chip = _parse_int(parts[1])
            if not 0 <= cur_chip < 8:
                raise ValueError(f"Line {lineno}: chip id {cur_chip} out of range 0..7")
            max_chip = max(max_chip, cur_chip)
            continue
        if code.startswith(".slice"):
            parts = code.split()
            sname = parts[1].upper()
            if sname not in SLICE_STR_TO_ID:
                raise ValueError(f"Line {lineno}: unknown slice '{sname}'")
            cur_slice = SLICE_STR_TO_ID[sname]
            continue
        key = (cur_chip, cur_slice)
        stmts.setdefault(key, [])
        labels.setdefault(key, {})
        while ":" in code:
            lbl, rest = code.split(":", 1)
            lbl = lbl.strip()
            if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", lbl):
                raise ValueError(f"Line {lineno}: invalid label '{lbl}'")
            labels[key][lbl] = len(stmts[key])
            code = rest.strip()
            if not code:
                break
        if code:
            stmts[key].append((lineno, code))

    num_chips = max_chip + 1
    imem: Dict[int, Dict[int, List[GroqVliwInstr]]] = {
        c: {s: [] for s in range(NUM_SLICES)} for c in range(num_chips)
    }

    # Pass 2: assemble each instruction
    for (chip, sl), sl_stmts in stmts.items():
        sl_labels = labels.get((chip, sl), {})
        for lineno, text in sl_stmts:
            tokens = text.replace(",", " ").split()
            op = tokens[0].upper()
            pos, kv = _parse_kv(tokens[1:])
            ins = GroqVliwInstr(
                target_slice=sl,
                trace_tag=_parse_int(kv["tag"]) & 0xFFFF if "tag" in kv else 0,
            )
            if "prec" in kv:
                pstr = kv["prec"].upper()
                ins.prec_mode = PREC_STR_TO_ID[pstr] if pstr in PREC_STR_TO_ID else _parse_int(pstr)

            # Universal ICU / control ops allowed on any slice
            if op == "NOP":
                ins.icu_op = RTL_ICU_NOP
            elif op == "NOP_DELAY":
                cnt = _parse_int(kv["n"] if "n" in kv else pos[0])
                ins.icu_op = RTL_ICU_NOP_DELAY
                ins.nop_delay_cnt = cnt & 0xFFFF
            elif op == "SYNC_BARRIER":
                mask = _parse_int(kv["mask"] if "mask" in kv else pos[0])
                ins.icu_op = RTL_ICU_SYNC_BARRIER
                ins.sync_mask = mask & 0xFF
            elif op == "NOTIFY":
                ins.icu_op = RTL_ICU_NOTIFY
            elif op in ("JUMP", "JUMP_IMM"):
                tgt = kv["target"] if "target" in kv else pos[0]
                pc = sl_labels[tgt] if tgt in sl_labels else _parse_int(tgt)
                ins.icu_op = RTL_ICU_JUMP_IMM
                ins.imm16 = pc & 0xFFFF
            elif op == "REALSYNC_ADJ":
                val = _parse_int(kv["offset"] if "offset" in kv else pos[0])
                ins.icu_op = RTL_ICU_REALSYNC_ADJ
                ins.imm16 = val & 0xFFFF
            elif op == "HALT":
                ins.icu_op = RTL_ICU_HALT
            elif op == "LOOP_SET":
                cnt = _parse_int(kv["count"] if "count" in kv else pos[0])
                slot = _parse_int(kv.get("slot", "0")) & 1
                ins.icu_op = RTL_ICU_LOOP_SET
                ins.nop_delay_cnt = cnt & 0xFFFF
                ins.sync_mask = slot
                if "target" in kv:
                    tgt = kv["target"]
                    ins.imm16 = (sl_labels[tgt] if tgt in sl_labels else _parse_int(tgt)) & 0xFFFF
            elif op == "LOOP_DEC":
                slot = _parse_int(kv.get("slot", "0")) & 1
                use_saved = 1 if ("target" not in kv and not pos) else 0
                ins.icu_op = RTL_ICU_LOOP_DEC
                ins.sync_mask = (use_saved << 1) | slot
                if "target" in kv or pos:
                    tgt = kv["target"] if "target" in kv else pos[0]
                    ins.imm16 = (sl_labels[tgt] if tgt in sl_labels else _parse_int(tgt)) & 0xFFFF
            # Memory Slice ops
            elif op in ("READ_E", "READ_W"):
                if sl not in (SLICE_MEM_W, SLICE_MEM_E):
                    raise ValueError(f"Line {lineno}: {op} invalid on {SLICE_ID_TO_STR[sl]}")
                ins.mem_op = RTL_MEM_READ_EAST if op == "READ_E" else RTL_MEM_READ_WEST
                ins.mem_base_addr = GroqVliwInstr.pack_mem_addr(
                    _parse_int(kv.get("bank", "0")), _parse_int(kv.get("addr", "0"))
                )
                ins.dst_stream = _parse_int(kv.get("dst", "0")) & 0xF
                ins.dst_dir_west = 1 if op == "READ_W" else 0
                ins.mem_stride = _parse_int(kv.get("stride", "0")) & 0xFF
                ins.vec_length = _parse_int(kv.get("len", "0")) & 0xFF
                if "agu" in kv and _parse_int(kv["agu"]):
                    ins.imm16 |= 1 << 2
            elif op in ("WRITE_E", "WRITE_W"):
                if sl not in (SLICE_MEM_W, SLICE_MEM_E):
                    raise ValueError(f"Line {lineno}: {op} invalid on {SLICE_ID_TO_STR[sl]}")
                ins.mem_op = RTL_MEM_WRITE_EAST if op == "WRITE_E" else RTL_MEM_WRITE_WEST
                ins.src_stream_a = _parse_int(kv.get("src", "0")) & 0x1F
                ins.mem_base_addr = GroqVliwInstr.pack_mem_addr(
                    _parse_int(kv.get("bank", "0")), _parse_int(kv.get("addr", "0"))
                )
                if "agu" in kv and _parse_int(kv["agu"]):
                    ins.imm16 |= 1 << 3
            elif op == "RW_DUAL":
                if sl not in (SLICE_MEM_W, SLICE_MEM_E):
                    raise ValueError(f"Line {lineno}: {op} invalid on {SLICE_ID_TO_STR[sl]}")
                ins.mem_op = RTL_MEM_RW_DUAL_BANK
                ins.src_stream_a = _parse_int(kv.get("src", "0")) & 0x1F
                wbank = _parse_int(kv.get("wbank", "0"))
                waddr = _parse_int(kv.get("waddr", "0"))
                rbank = _parse_int(kv.get("rbank", "1"))
                raddr = _parse_int(kv.get("raddr", "0"))
                if wbank == rbank:
                    raise ValueError(f"Line {lineno}: RW_DUAL requires distinct wbank/rbank (got {wbank})")
                ins.mem_base_addr, ins.mem_stride, ins.vec_length = pack_dual_mem_fields(
                    wbank, waddr, rbank, raddr
                )
                ins.dst_stream = _parse_int(kv.get("dst", "0")) & 0xF
                dstr = kv.get("dir", "W" if sl == SLICE_MEM_E else "E").upper()
                ins.dst_dir_west = 1 if dstr in ("W", "WEST", "1") else 0
            elif op == "STRIDE_CFG":
                ins.mem_op = RTL_MEM_STRIDE_CFG
                ins.mem_base_addr = GroqVliwInstr.pack_mem_addr(
                    _parse_int(kv.get("bank", "0")), _parse_int(kv.get("addr", "0"))
                )
                ins.mem_stride = _parse_int(kv.get("stride", "1")) & 0xFF
                ins.vec_length = _parse_int(kv.get("count", "1")) & 0xFF
                ins.imm16 = _parse_int(kv.get("mode", "0")) & 0x3
            elif op == "BANK_SLEEP":
                ins.mem_op = RTL_MEM_BANK_SLEEP
                ins.imm16 = _parse_int(kv.get("mask", pos[0] if pos else "0")) & 0xF
            # SXM ops
            elif op in SXM_OP_MAP:
                if sl != SLICE_SXM:
                    raise ValueError(f"Line {lineno}: SXM op {op} invalid on {SLICE_ID_TO_STR[sl]}")
                ins.sxm_op = SXM_OP_MAP[op]
                ins.src_stream_a = _parse_int(kv.get("src", "0")) & 0x1F
                ins.dst_stream = _parse_int(kv.get("dst", "0")) & 0xF
                dstr = kv.get("dir", "E").upper()
                ins.dst_dir_west = 1 if dstr in ("W", "WEST", "1") else 0
                sh = _parse_int(kv.get("shift", "0")) & 0xF
                lane = _parse_int(kv.get("lane", "0")) & 0xF
                ins.sxm_shift_amt = (lane << 4) | sh
                bfly = _parse_int(kv.get("mask", "0")) & 0xF
                tidx = _parse_int(kv.get("tidx", "0")) & 0xF
                rneg = 1 if _parse_int(kv.get("rope_neg", "0")) else 0
                ins.imm16 = (rneg << 8) | (tidx << 4) | bfly
            # VXM ops
            elif op in VXM_OP_MAP:
                if sl != SLICE_VXM:
                    raise ValueError(f"Line {lineno}: VXM op {op} invalid on {SLICE_ID_TO_STR[sl]}")
                ins.vxm_op = VXM_OP_MAP[op]
                ins.src_stream_a = _parse_int(kv.get("src_a", kv.get("src", "0"))) & 0x1F
                ins.src_stream_b = _parse_int(kv.get("src_b", str(ins.src_stream_a))) & 0x1F
                ins.dst_stream = _parse_int(kv.get("dst", "0")) & 0xF
                dstr = kv.get("dir", "E").upper()
                ins.dst_dir_west = 1 if dstr in ("W", "WEST", "1") else 0
                sc = _parse_int(kv.get("src_c", "0")) & 0x1F
                sh = _parse_int(kv.get("shift", kv.get("plane", "0"))) & 0x7
                acc_s = kv.get("acc", "NONE").upper()
                use_acc = acc_s in ("W", "E", "1", "TRUE") or bool(_parse_int(kv.get("use_acc", "0")))
                sel_e = acc_s == "E"
                snap_only = bool(_parse_int(kv.get("snap_only", "0")))
                ins.imm16 = encode_vxm_quant_imm(sh, use_acc, sel_e, snap_only, sc)
            # MXM ops
            elif op in ("LOAD_W_B0", "LOAD_W_B1", "SWAP_W", "EXEC", "ACCUM_CLEAR", "ACCUM_PRELOAD", "ACCUM_FLUSH"):
                if sl not in (SLICE_MXM_W, SLICE_MXM_E):
                    raise ValueError(f"Line {lineno}: MXM op {op} invalid on {SLICE_ID_TO_STR[sl]}")
                if op == "LOAD_W_B0":
                    ins.mxm_op = RTL_MXM_LOAD_WEIGHT_B0
                    ins.src_stream_b = _parse_int(kv.get("src", kv.get("src_b", "0"))) & 0x1F
                    auto_row = 1 if _parse_int(kv.get("auto_row", "0")) else 0
                    ins.imm16 = (auto_row << 4) | (_parse_int(kv.get("row", "0")) & 0xF)
                elif op == "LOAD_W_B1":
                    ins.mxm_op = RTL_MXM_LOAD_WEIGHT_B1
                    ins.src_stream_b = _parse_int(kv.get("src", kv.get("src_b", "0"))) & 0x1F
                    auto_row = 1 if _parse_int(kv.get("auto_row", "0")) else 0
                    ins.imm16 = (auto_row << 4) | (_parse_int(kv.get("row", "0")) & 0xF)
                elif op == "SWAP_W":
                    ins.mxm_op = RTL_MXM_SWAP_WEIGHT
                elif op == "EXEC":
                    ins.mxm_op = RTL_MXM_SYSTOLIC_EXEC
                    ins.src_stream_a = _parse_int(kv.get("src", kv.get("src_a", "0"))) & 0x1F
                    ins.dst_stream = _parse_int(kv.get("dst", "0")) & 0xF
                    dstr = kv.get("dir", "W").upper()
                    ins.dst_dir_west = 1 if dstr in ("W", "WEST", "1") else 0
                elif op == "ACCUM_CLEAR":
                    ins.mxm_op = RTL_MXM_ACCUM_CLEAR
                elif op == "ACCUM_PRELOAD":
                    ins.mxm_op = RTL_MXM_ACCUM_PRELOAD
                elif op == "ACCUM_FLUSH":
                    ins.mxm_op = RTL_MXM_ACCUM_FLUSH
            # NIM ops
            elif op in ("SEND", "RECV", "REALSYNC_PING", "FORWARD", "ALLREDUCE_ADD", "DESKEW_CAL", "LOOPBACK"):
                if sl != SLICE_NIM:
                    raise ValueError(f"Line {lineno}: NIM op {op} invalid on {SLICE_ID_TO_STR[sl]}")
                nim_map = {
                    "SEND": RTL_NIM_TX_CHIP2CHIP,
                    "RECV": RTL_NIM_RX_CHIP2CHIP,
                    "REALSYNC_PING": RTL_NIM_REALSYNC_PING,
                    "FORWARD": RTL_NIM_ROUTE_BYPASS,
                    "ALLREDUCE_ADD": RTL_NIM_ALLREDUCE_ADD,
                    "DESKEW_CAL": RTL_NIM_DESKEW_CAL,
                    "LOOPBACK": RTL_NIM_LOOPBACK,
                }
                ins.nim_op = nim_map[op]
                ins.src_stream_a = _parse_int(kv.get("src", "0")) & 0x1F
                ins.dst_stream = _parse_int(kv.get("dst", "0")) & 0xF
                ins.dst_dir_west = 0
                dst_c = _parse_int(kv.get("dst_chip", "0")) & 0xF
                ugal = 1 if _parse_int(kv.get("ugal", "0")) else 0
                cong = 1 if _parse_int(kv.get("cong", "0")) else 0
                ins.imm16 = (cong << 5) | (ugal << 4) | dst_c
            else:
                raise ValueError(f"Line {lineno}: unrecognized opcode '{op}' on {SLICE_ID_TO_STR[sl]}")

            # Zero-overhead hardware loop piggyback: any functional instruction can carry loop_dec=<0|1>
            if "loop_dec" in kv and ins.icu_op == RTL_ICU_NOP:
                slot = _parse_int(kv["loop_dec"]) & 1
                ins.icu_op = RTL_ICU_LOOP_DEC
                ins.sync_mask = (1 << 1) | slot

            imem[chip][sl].append(ins)

    return AssembledProgram(num_chips=num_chips, imem=imem, labels=labels)


def disassemble_instr(ins: GroqVliwInstr) -> str:
    """Disassemble one 144-bit `GroqVliwInstr` back into canonical `.gasm` text."""
    has_func = (ins.mem_op != RTL_MEM_NOP) or (ins.sxm_op != RTL_SXM_NOP) or (ins.vxm_op != RTL_VXM_NOP) or (ins.mxm_op != RTL_MXM_NOP) or (ins.nim_op != RTL_NIM_NOP)
    # All functional slices support a fused decrement. Keep these fields in
    # one suffix so a particular opcode cannot drop its loop or precision.
    suffix = ""
    if ins.prec_mode != RTL_PREC_INT8 or ins.vxm_op != RTL_VXM_NOP or ins.mxm_op == RTL_MXM_SYSTOLIC_EXEC:
        suffix += f" prec={PREC_ID_TO_STR.get(ins.prec_mode, str(ins.prec_mode))}"
    if has_func and ins.icu_op == RTL_ICU_LOOP_DEC:
        suffix += f" loop_dec={ins.sync_mask & 1}"
    if ins.trace_tag:
        suffix += f" tag={ins.trace_tag}"
    if ins.icu_op != RTL_ICU_NOP and not has_func:
        if ins.icu_op == RTL_ICU_NOP_DELAY:
            return f"NOP_DELAY {ins.nop_delay_cnt}{suffix}"
        if ins.icu_op == RTL_ICU_SYNC_BARRIER:
            return f"SYNC_BARRIER mask=0x{ins.sync_mask:02x}{suffix}"
        if ins.icu_op == RTL_ICU_NOTIFY:
            return f"NOTIFY{suffix}"
        if ins.icu_op == RTL_ICU_JUMP_IMM:
            return f"JUMP {ins.imm16}{suffix}"
        if ins.icu_op == RTL_ICU_REALSYNC_ADJ:
            return f"REALSYNC_ADJ {ins.imm16}{suffix}"
        if ins.icu_op == RTL_ICU_HALT:
            return f"HALT{suffix}"
        if ins.icu_op == RTL_ICU_LOOP_SET:
            tgt_s = f" target={ins.imm16}" if ins.imm16 else ""
            return f"LOOP_SET count={ins.nop_delay_cnt} slot={ins.sync_mask & 1}{tgt_s}{suffix}"
        if ins.icu_op == RTL_ICU_LOOP_DEC:
            # Zero and an omitted target both select the saved PC in RTL,
            # but only the latter sets sync_mask[1] in the encoded word.
            tgt_s = "" if (ins.sync_mask & 2) else f" target={ins.imm16}"
            return f"LOOP_DEC slot={ins.sync_mask & 1}{tgt_s}{suffix}"
    if ins.mem_op != RTL_MEM_NOP:
        bank, addr = GroqVliwInstr.unpack_mem_addr(ins.mem_base_addr)
        agu_rd_s = " agu=1" if ((ins.imm16 >> 2) & 1) else ""
        agu_wr_s = " agu=1" if ((ins.imm16 >> 3) & 1) else ""
        if ins.mem_op in (RTL_MEM_READ_EAST, RTL_MEM_READ_WEST):
            if ins.mem_stride:
                agu_rd_s += f" stride={ins.mem_stride}"
            if ins.vec_length:
                agu_rd_s += f" len={ins.vec_length}"
        if ins.mem_op == RTL_MEM_READ_EAST:
            return f"READ_E bank={bank} addr={addr} dst={ins.dst_stream & 0xF}{agu_rd_s}{suffix}"
        if ins.mem_op == RTL_MEM_READ_WEST:
            return f"READ_W bank={bank} addr={addr} dst={ins.dst_stream & 0xF}{agu_rd_s}{suffix}"
        if ins.mem_op == RTL_MEM_WRITE_EAST:
            return f"WRITE_E src={ins.src_stream_a} bank={bank} addr={addr}{agu_wr_s}{suffix}"
        if ins.mem_op == RTL_MEM_WRITE_WEST:
            return f"WRITE_W src={ins.src_stream_a} bank={bank} addr={addr}{agu_wr_s}{suffix}"
        if ins.mem_op == RTL_MEM_RW_DUAL_BANK:
            wb, wa, rb, ra = unpack_dual_mem_fields(ins.mem_base_addr, ins.mem_stride, ins.vec_length)
            dstr = "W" if ins.dst_dir_west else "E"
            return (
                f"RW_DUAL src={ins.src_stream_a} wbank={wb} waddr={wa} "
                f"rbank={rb} raddr={ra} dst={ins.dst_stream & 0xF} dir={dstr}{suffix}"
            )
        if ins.mem_op == RTL_MEM_STRIDE_CFG:
            return f"STRIDE_CFG bank={bank} addr={addr} stride={ins.mem_stride} count={ins.vec_length} mode={ins.imm16 & 3}{suffix}"
        if ins.mem_op == RTL_MEM_BANK_SLEEP:
            return f"BANK_SLEEP mask=0x{ins.imm16 & 0xF:x}{suffix}"
    if ins.sxm_op != RTL_SXM_NOP:
        name = SXM_ID_TO_NAME[ins.sxm_op]
        dstr = "W" if ins.dst_dir_west else "E"
        sh = ins.sxm_shift_amt & 0xF
        lane = (ins.sxm_shift_amt >> 4) & 0xF
        bfly = ins.imm16 & 0xF
        tidx = (ins.imm16 >> 4) & 0xF
        rneg = (ins.imm16 >> 8) & 1
        return (
            f"{name} src={ins.src_stream_a} dst={ins.dst_stream & 0xF} dir={dstr} "
            f"shift={sh} lane={lane} mask={bfly} tidx={tidx} rope_neg={rneg}{suffix}"
        )
    if ins.vxm_op != RTL_VXM_NOP:
        name = VXM_ID_TO_NAME[ins.vxm_op]
        dstr = "W" if ins.dst_dir_west else "E"
        sc = ins.imm16 & 0x1F
        sh = (ins.imm16 >> 5) & 0x7
        use_acc = (ins.imm16 >> 8) & 1
        sel_e = (ins.imm16 >> 9) & 1
        snap_only = (ins.imm16 >> 10) & 1
        acc_s = ("E" if sel_e else "W") if use_acc else "NONE"
        return (
            f"{name} src_a={ins.src_stream_a} src_b={ins.src_stream_b} src_c={sc} "
            f"dst={ins.dst_stream & 0xF} dir={dstr} shift={sh} "
            f"acc={acc_s} snap_only={snap_only}{suffix}"
        )
    if ins.mxm_op != RTL_MXM_NOP:
        if ins.mxm_op == RTL_MXM_LOAD_WEIGHT_B0:
            ar_s = " auto_row=1" if ((ins.imm16 >> 4) & 1) else ""
            return f"LOAD_W_B0 src={ins.src_stream_b} row={ins.imm16 & 0xF}{ar_s}{suffix}"
        if ins.mxm_op == RTL_MXM_LOAD_WEIGHT_B1:
            ar_s = " auto_row=1" if ((ins.imm16 >> 4) & 1) else ""
            return f"LOAD_W_B1 src={ins.src_stream_b} row={ins.imm16 & 0xF}{ar_s}{suffix}"
        if ins.mxm_op == RTL_MXM_SWAP_WEIGHT:
            return f"SWAP_W{suffix}"
        if ins.mxm_op == RTL_MXM_SYSTOLIC_EXEC:
            dstr = "W" if ins.dst_dir_west else "E"
            return f"EXEC src={ins.src_stream_a} dst={ins.dst_stream & 0xF} dir={dstr}{suffix}"
        if ins.mxm_op == RTL_MXM_ACCUM_CLEAR:
            return f"ACCUM_CLEAR{suffix}"
        if ins.mxm_op == RTL_MXM_ACCUM_PRELOAD:
            return f"ACCUM_PRELOAD{suffix}"
        if ins.mxm_op == RTL_MXM_ACCUM_FLUSH:
            return f"ACCUM_FLUSH{suffix}"
    if ins.nim_op != RTL_NIM_NOP:
        nim_rev = {
            RTL_NIM_TX_CHIP2CHIP: "SEND",
            RTL_NIM_RX_CHIP2CHIP: "RECV",
            RTL_NIM_REALSYNC_PING: "REALSYNC_PING",
            RTL_NIM_ROUTE_BYPASS: "FORWARD",
            RTL_NIM_ALLREDUCE_ADD: "ALLREDUCE_ADD",
            RTL_NIM_DESKEW_CAL: "DESKEW_CAL",
            RTL_NIM_LOOPBACK: "LOOPBACK",
        }
        name = nim_rev[ins.nim_op]
        dst_c = ins.imm16 & 0xF
        ugal = (ins.imm16 >> 4) & 1
        cong = (ins.imm16 >> 5) & 1
        return f"{name} src={ins.src_stream_a} dst={ins.dst_stream & 0xF} dst_chip={dst_c} ugal={ugal} cong={cong}{suffix}"
    return f"NOP{suffix}"


def disassemble_program(imem: Dict[int, Dict[int, List[GroqVliwInstr]]]) -> str:
    """Disassemble a multi-chip per-slice IMEM table into `.gasm` assembly text."""
    out: List[str] = ["; Groq LPU 144-bit Deterministic VLIW Assembly (.gasm)"]
    for chip in sorted(imem.keys()):
        out.append(f".chip {chip}")
        for sl in range(NUM_SLICES):
            instrs = imem[chip].get(sl, [])
            if not instrs:
                continue
            out.append(f"  .slice {SLICE_ID_TO_STR[sl]}")
            for ins in instrs:
                out.append(f"    {disassemble_instr(ins)}")
    return "\n".join(out) + "\n"
