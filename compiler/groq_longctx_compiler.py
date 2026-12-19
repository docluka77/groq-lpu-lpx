#!/usr/bin/env python3
"""
8-Chip Context-Parallel (Split-KV) Systolic Flash-Attention VLIW Compiler
with 2-Slot Nested Hardware Loop Compression (Outer Block Loop x Inner AGU Load).

Compiles long-context Attention (L = 128 .. 8,192 tokens across 8 chips) onto
`rtl/groq_programmable_cluster.sv` (64 spatial slices, P_IMEM_DEPTH=1024,
1024-row/bank SRAM) using pure 144-bit VLIW instructions:
  - Each chip owns L/8 KV tokens arranged as B_c = L/128 tiles of 16 tokens
    (up to 64 tiles = 1,024 tokens/chip = 8,192 tokens resident across 8 chips!).
  - Supports two modes:
      1) `sxm_dynamic`: Native (L, 16) K layout -> live SXM 16x16 transpose -> MXM_W.
      2) `tiled_kt`: Tile-transposed K^T in MEM_W Bank 3 + native V in MEM_E Bank 3
         with dual-hemisphere parallel AGU loads + zero-roundtrip VXM->MXM_E P@V.
  - Uses 2-slot nested ICU hardware loops (Slot 1 = outer KV block loop up to
    15 blocks = 240 rows per AGU descriptor; Slot 0 = inner 16-row AGU/auto_row
    load loop) to keep compressed IMEM depth O(1) (~230-380 entries << 1,024)
    even at L = 8,192 tokens!
  - Finishes with a 3-stage Dragonfly tree Online-Softmax merge across all 8 chips.
"""
from __future__ import annotations

from typing import Dict, List, Tuple
import numpy as np

from compiler.groq_assembler import assemble, disassemble_program
from compiler.groq_llm_ops import (
    RTL_SXM_TRANSPOSE_LOAD,
    RTL_SXM_TRANSPOSE_READ,
    RTL_VXM_MAX_ELEM,
    _make_helpers,
    rtl_max_elem_vec,
)
from compiler.groq_model_compiler import (
    CompiledClusterBinary,
    EightChipScheduleGrid,
    GroqVliwInstr,
    NUM_SLICES,
    RTL_ICU_LOOP_DEC,
    RTL_ICU_LOOP_SET,
    RTL_ICU_NOP,
    RTL_ICU_NOP_DELAY,
    RTL_MEM_READ_EAST,
    RTL_MEM_READ_WEST,
    RTL_MEM_STRIDE_CFG,
    RTL_MEM_WRITE_EAST,
    RTL_MEM_WRITE_WEST,
    RTL_MXM_ACCUM_CLEAR,
    RTL_MXM_LOAD_WEIGHT_B0,
    RTL_MXM_SYSTOLIC_EXEC,
    RTL_NIM_TX_CHIP2CHIP,
    RTL_PREC_INT8,
    RTL_PREC_INT8_RNE,
    RTL_VXM_QUANT_CLIP,
    RTL_VXM_REDUCE_MAX,
    RTL_VXM_SOFTMAX_EXP,
    RTL_VXM_SUB,
    RTL_VXM_VADD,
    RTL_VXM_VMUL,
    SLICE_MEM_E,
    SLICE_MEM_W,
    SLICE_MXM_E,
    SLICE_MXM_W,
    SLICE_NIM,
    SLICE_SXM,
    SLICE_VXM,
    SramLifetimeAllocator,
    _is_pure_nop,
    compress_slice_with_hw_loops,
    encode_vxm_quant_imm,
    rtl_exp_lut_vec,
    rtl_quant_rne_vec,
    rtl_sat_add_vec,
    rtl_vxm_mul_vec,
    rtl_vxm_reduce_max_vec,
    rtl_vxm_sub_vec,
    verify_compressed_slice_equivalence,
)


def _golden_online_merge(
    m_a: np.ndarray, o_a: np.ndarray, m_b: np.ndarray, o_b: np.ndarray
) -> Tuple[np.ndarray, np.ndarray]:
    """Bit-exact RTL Online-Softmax merge of two partial (m, O) states."""
    m_ab = rtl_max_elem_vec(m_a, m_b)
    aa = rtl_quant_rne_vec(rtl_exp_lut_vec(rtl_vxm_sub_vec(m_a, m_ab)).astype(np.int32), 5)
    ab = rtl_quant_rne_vec(rtl_exp_lut_vec(rtl_vxm_sub_vec(m_b, m_ab)).astype(np.int32), 5)
    oa_sc = rtl_quant_rne_vec(rtl_vxm_mul_vec(o_a, aa).astype(np.int32), 2)
    ob_sc = rtl_quant_rne_vec(rtl_vxm_mul_vec(o_b, ab).astype(np.int32), 2)
    return m_ab, rtl_sat_add_vec(oa_sc, ob_sc)


def _compress_nop_runs(sl: int, seq: List[GroqVliwInstr]) -> List[GroqVliwInstr]:
    out: List[GroqVliwInstr] = []
    i = 0
    n = len(seq)
    while i < n:
        if _is_pure_nop(seq[i]):
            run = 0
            tag = seq[i].trace_tag
            while i + run < n and _is_pure_nop(seq[i + run]):
                run += 1
            rem = run
            while rem > 0:
                chunk = min(rem, 65536)
                if chunk >= 2:
                    out.append(GroqVliwInstr(target_slice=sl, icu_op=RTL_ICU_NOP_DELAY, nop_delay_cnt=chunk - 1, trace_tag=tag))
                else:
                    out.append(GroqVliwInstr(target_slice=sl, trace_tag=tag))
                rem -= chunk
            i += run
        else:
            out.append(seq[i])
            i += 1
    return out


def _compress_with_nested_segments(
    sl: int,
    unrolled_s: List[GroqVliwInstr],
    segments: List[Tuple[int, int, int, int]],  # (t_start, n_iters, period, base_row)
) -> Tuple[List[GroqVliwInstr], int]:
    """Compress slice schedule using 2-slot nested hardware loops on specified KV-block segments."""
    if not segments:
        return compress_slice_with_hw_loops(sl, unrolled_s)

    out: List[GroqVliwInstr] = []
    loops = 0
    cur = 0
    for t_start, n_iters, period, base_row in segments:
        seg_end = t_start + n_iters * period
        # If this slice is 100% idle across the entire segment (e.g., NIM/ICU), skip nested loop so NOP_DELAY collapses it to 1 instr!
        if all(_is_pure_nop(u) for u in unrolled_s[t_start:seg_end]):
            continue
        # Prefix before setup instructions
        setup_start = t_start - (2 if sl in (SLICE_MEM_W, SLICE_MEM_E) else 1)
        if setup_start > cur:
            pref, nl = compress_slice_with_hw_loops(sl, unrolled_s[cur:setup_start])
            out.extend(pref)
            loops += nl

        # Check all leading setup slots are pure NOP
        for ts in range(setup_start, t_start):
            if not _is_pure_nop(unrolled_s[ts]):
                raise AssertionError(f"Nested loop setup slot busy slice={sl} t={ts}")

        if sl in (SLICE_MEM_W, SLICE_MEM_E):
            # Configure AGU once for entire n_iters * 16 contiguous KV rows (<= 240 <= 255)
            out.append(GroqVliwInstr(
                target_slice=sl,
                mem_op=RTL_MEM_STRIDE_CFG,
                mem_base_addr=GroqVliwInstr.pack_mem_addr(3, base_row),
                mem_stride=1,
                vec_length=n_iters * 16,
                imm16=0,
                trace_tag=unrolled_s[setup_start].trace_tag,
            ))

        # Outer loop setup on Slot 1 (target = next PC = start of body)
        out.append(GroqVliwInstr(
            target_slice=sl,
            icu_op=RTL_ICU_LOOP_SET,
            nop_delay_cnt=n_iters,
            sync_mask=1,  # slot 1
            trace_tag=unrolled_s[t_start - 1].trace_tag,
        ))
        loops += 1

        # Build compressed single-iteration body (period - 1 cycles + 1-cycle LOOP_DEC slot=1)
        body_raw = unrolled_s[t_start : t_start + period - 1]
        if not _is_pure_nop(unrolled_s[t_start + period - 1]):
            raise AssertionError(f"Nested loop tail slot busy slice={sl} t={t_start + period - 1}")

        if sl in (SLICE_MEM_W, SLICE_MEM_E):
            # Inside body: cycle 0 is pure NOP -> LOOP_SET count=16 slot=0; cycles 1..16 -> single AGU READ with loop_dec=0
            first_rd = body_raw[1]
            if not _is_pure_nop(body_raw[0]) or first_rd.mem_op not in (RTL_MEM_READ_EAST, RTL_MEM_READ_WEST):
                raise AssertionError(f"Expected 16-row AGU read at body[1..16] slice={sl}")
            body_comp: List[GroqVliwInstr] = [
                GroqVliwInstr(target_slice=sl, icu_op=RTL_ICU_LOOP_SET, nop_delay_cnt=16, sync_mask=0, trace_tag=body_raw[0].trace_tag),
                GroqVliwInstr(
                    target_slice=sl,
                    icu_op=RTL_ICU_LOOP_DEC,
                    sync_mask=0x2,  # slot 0, use_saved=1
                    mem_op=first_rd.mem_op,
                    mem_base_addr=GroqVliwInstr.pack_mem_addr(3, base_row),
                    dst_stream=first_rd.dst_stream,
                    dst_dir_west=first_rd.dst_dir_west,
                    imm16=(1 << 2),  # rd_agu_use=1
                    trace_tag=first_rd.trace_tag,
                ),
            ]
            loops += 1
            body_comp.extend(_compress_nop_runs(sl, body_raw[17:]))
        else:
            # For MXM_W/MXM_E, compress_slice_with_hw_loops automatically folds the inner 16-row LOAD_W_B0 on Slot 0!
            # For VXM/SXM/NIM/ICU, it compresses idle runs with NOP_DELAY!
            body_comp, nl = compress_slice_with_hw_loops(sl, body_raw)
            loops += nl

        out.extend(body_comp)
        # Final cycle of iteration: pure LOOP_DEC slot=1 (use_saved=1)
        out.append(GroqVliwInstr(
            target_slice=sl,
            icu_op=RTL_ICU_LOOP_DEC,
            sync_mask=0x3,  # use_saved=1, slot=1
            trace_tag=unrolled_s[t_start + period - 1].trace_tag,
        ))
        cur = t_start + n_iters * period

    if cur < len(unrolled_s):
        tail, nl = compress_slice_with_hw_loops(sl, unrolled_s[cur:])
        out.extend(tail)
        loops += nl
    return out, loops


def compile_splitkv_systolic_flash_attention(
    name: str,
    q_vec: np.ndarray,       # (16,) int8
    k_cache: np.ndarray,     # (L, 16) int8, L multiple of 128 in [128, 8192]
    v_cache: np.ndarray,     # (L, 16) int8
    mode: str = "tiled_kt",  # "tiled_kt" or "sxm_dynamic"
    quant_shift_qk: int = 4,
    quant_shift_pv: int = 7,
) -> CompiledClusterBinary:
    L = int(k_cache.shape[0])
    if q_vec.shape != (16,) or k_cache.shape != (L, 16) or v_cache.shape != (L, 16):
        raise ValueError(f"Invalid shapes: q={q_vec.shape} k={k_cache.shape} v={v_cache.shape}")
    if L < 128 or L % 128 != 0 or L > 8192:
        raise ValueError(f"Context length L must be a multiple of 128 in [128, 8192], got {L}")
    if mode not in ("tiled_kt", "sxm_dynamic"):
        raise ValueError(f"Unsupported mode: {mode}")

    blocks_per_chip = L // 128
    toks_per_chip = blocks_per_chip * 16

    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []
    emit_unary, emit_binary, emit_checkpoint = _make_helpers(grid, name, expected_commits)

    alloc.allocate("q_vec", SLICE_MEM_W, 1, 4, 0, -1)
    alloc.allocate("flash_state", SLICE_MEM_W, 2, 32, 0, -1)
    alloc.allocate(f"k_shard_{toks_per_chip}tok", SLICE_MEM_W, 3, toks_per_chip, 0, -1)
    alloc.allocate(f"v_shard_{toks_per_chip}tok", SLICE_MEM_E, 3, toks_per_chip, 0, -1)

    q_i8 = q_vec.astype(np.int8)
    k_i8 = k_cache.astype(np.int8)
    v_i8 = v_cache.astype(np.int8)

    for c in range(8):
        mem_w_init[c][(1, 0)] = q_i8.copy()
        tok0 = c * toks_per_chip
        for blk in range(blocks_per_chip):
            k_blk = k_i8[tok0 + blk * 16 : tok0 + (blk + 1) * 16]
            v_blk = v_i8[tok0 + blk * 16 : tok0 + (blk + 1) * 16]
            k_store = k_blk.T if mode == "tiled_kt" else k_blk
            for r in range(16):
                mem_w_init[c][(3, blk * 16 + r)] = k_store[r].copy()
                mem_e_init[c][(3, blk * 16 + r)] = v_blk[r].copy()

    # Golden per-chip local online-softmax
    chip_m: Dict[int, np.ndarray] = {}
    chip_o: Dict[int, np.ndarray] = {}
    for c in range(8):
        tok0 = c * toks_per_chip
        m_run = None
        o_run = None
        for blk in range(blocks_per_chip):
            k_blk = k_i8[tok0 + blk * 16 : tok0 + (blk + 1) * 16]
            v_blk = v_i8[tok0 + blk * 16 : tok0 + (blk + 1) * 16]
            s_tile = rtl_quant_rne_vec(k_blk.astype(np.int32) @ q_i8.astype(np.int32), quant_shift_qk)
            m_blk = rtl_vxm_reduce_max_vec(s_tile)
            m_new = m_blk if blk == 0 else rtl_max_elem_vec(m_run, m_blk)
            w_blk = rtl_exp_lut_vec(rtl_vxm_sub_vec(s_tile, m_new))
            o_blk = rtl_quant_rne_vec(v_blk.T.astype(np.int32) @ w_blk.astype(np.int32), quant_shift_pv)
            if blk == 0:
                m_run = m_new
                o_run = o_blk
            else:
                alpha = rtl_quant_rne_vec(rtl_exp_lut_vec(rtl_vxm_sub_vec(m_run, m_new)).astype(np.int32), 5)
                o_prev = rtl_quant_rne_vec(rtl_vxm_mul_vec(o_run, alpha).astype(np.int32), 2)
                o_run = rtl_sat_add_vec(o_prev, o_blk)
                m_run = m_new
        chip_m[c] = m_run
        chip_o[c] = o_run

    all_chips = list(range(8))

    def emit_kv_block(blk: int, t0: int, is_first: bool) -> int:
        """Emit one fixed-duration 16-token KV block starting at t0.
        Always loads into MXM_W/MXM_E Bank 0 (zero SWAP_W -> identical instruction template across all blk>=1!).
        Cycle t0+0 is kept pure NOP across all slices (for inner Slot 0 LOOP_SET on MEM_W/MEM_E)."""
        row0 = blk * 16
        t_rd = t0 + 1
        for c in all_chips:
            for r in range(16):
                grid.place(c, t_rd + r, SLICE_MEM_E, GroqVliwInstr(
                    mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(3, row0 + r),
                    dst_stream=4, dst_dir_west=1,
                ))
                grid.place(c, t_rd + 2 + r, SLICE_MXM_E, GroqVliwInstr(
                    mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=20, imm16=r,
                ))
                if mode == "tiled_kt":
                    grid.place(c, t_rd + r, SLICE_MEM_W, GroqVliwInstr(
                        mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(3, row0 + r),
                        dst_stream=3, dst_dir_west=0,
                    ))
                    grid.place(c, t_rd + 4 + r, SLICE_MXM_W, GroqVliwInstr(
                        mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r,
                    ))
                else:
                    grid.place(c, t_rd + r, SLICE_MEM_W, GroqVliwInstr(
                        mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(3, row0 + r),
                        dst_stream=4, dst_dir_west=0,
                    ))
                    grid.place(c, t_rd + 2 + r, SLICE_SXM, GroqVliwInstr(
                        sxm_op=RTL_SXM_TRANSPOSE_LOAD, src_stream_a=4, imm16=(r << 4),
                    ))
                    grid.place(c, t_rd + 19 + r, SLICE_SXM, GroqVliwInstr(
                        sxm_op=RTL_SXM_TRANSPOSE_READ, dst_stream=3, dst_dir_west=0, imm16=(r << 4),
                    ))
                    grid.place(c, t_rd + 22 + r, SLICE_MXM_W, GroqVliwInstr(
                        mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r,
                    ))
        tq = t_rd + (21 if mode == "tiled_kt" else 39)
        for c in all_chips:
            grid.place(c, tq, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 0), dst_stream=2, dst_dir_west=0,
            ))
            grid.place(c, tq + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
            grid.place(c, tq + 4, SLICE_MXM_W, GroqVliwInstr(
                mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1,
            ))
            grid.place(c, tq + 7, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=6, dst_dir_west=1,
                imm16=encode_vxm_quant_imm(quant_shift_qk, True, False, False),
            ))
            grid.place(c, tq + 10, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=22, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0),
            ))
        t = tq + 11
        if is_first:
            t = emit_unary(all_chips, t, 2, 0, RTL_VXM_REDUCE_MAX, 2, 2)
        else:
            t = emit_unary(all_chips, t, 2, 0, RTL_VXM_REDUCE_MAX, 2, 1)
            t = emit_binary(all_chips, t, 2, 4, 2, 1, RTL_VXM_MAX_ELEM, 2, 2)
        t = emit_binary(all_chips, t, 2, 0, 2, 2, RTL_VXM_SUB, 2, 3)

        te = t
        o_dst_row = 5 if is_first else 6
        for c in all_chips:
            grid.place(c, te, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3), dst_stream=4, dst_dir_west=0,
            ))
            grid.place(c, te + 3, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_SOFTMAX_EXP, src_stream_a=4, dst_stream=5, dst_dir_west=0,
            ))
            grid.place(c, te + 6, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
            grid.place(c, te + 7, SLICE_MXM_E, GroqVliwInstr(
                mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=5, dst_stream=2, dst_dir_west=1,
            ))
            grid.place(c, te + 10, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=6, dst_dir_west=1,
                imm16=encode_vxm_quant_imm(quant_shift_pv, True, True, True),
            ))
            grid.place(c, te + 13, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=22, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, o_dst_row),
            ))
        t = te + 14
        if is_first:
            t = emit_unary(all_chips, t, 2, 2, RTL_VXM_QUANT_CLIP, 2, 4, prec=RTL_PREC_INT8_RNE, imm=0)
        else:
            t = emit_binary(all_chips, t, 2, 4, 2, 2, RTL_VXM_SUB, 2, 7)
            t = emit_unary(all_chips, t, 2, 7, RTL_VXM_SOFTMAX_EXP, 2, 7)
            t = emit_unary(all_chips, t, 2, 7, RTL_VXM_QUANT_CLIP, 2, 7, prec=RTL_PREC_INT8_RNE,
                           imm=encode_vxm_quant_imm(5, False, False, False))
            t = emit_binary(all_chips, t, 2, 5, 2, 7, RTL_VXM_VMUL, 2, 8)
            t = emit_unary(all_chips, t, 2, 8, RTL_VXM_QUANT_CLIP, 2, 8, prec=RTL_PREC_INT8_RNE,
                           imm=encode_vxm_quant_imm(2, False, False, False))
            t = emit_binary(all_chips, t, 2, 8, 2, 6, RTL_VXM_VADD, 2, 5)
            t = emit_unary(all_chips, t, 2, 2, RTL_VXM_QUANT_CLIP, 2, 4, prec=RTL_PREC_INT8_RNE, imm=0)
        # Leave 1 clean tail NOP cycle for outer Slot 1 LOOP_DEC
        return t + 1

    # Block 0 (initializes m_run & o_run)
    t = emit_kv_block(0, t0=2, is_first=True)

    # Blocks 1..blocks_per_chip-1 grouped into nested-loop segments (max 15 blocks = 240 rows <= 255 per AGU cfg!)
    nested_segments: List[Tuple[int, int, int, int]] = []
    blk = 1
    while blk < blocks_per_chip:
        n_seg = min(15, blocks_per_chip - blk)
        if n_seg >= 2:
            t += 2  # 2 pure NOPs for MEM_STRIDE_CFG + outer Slot 1 LOOP_SET
            seg_start = t
            t_first_end = emit_kv_block(blk, t0=t, is_first=False)
            period = t_first_end - seg_start
            t = t_first_end
            for k in range(1, n_seg):
                t_end = emit_kv_block(blk + k, t0=t, is_first=False)
                assert t_end - t == period, "Non-uniform block period!"
                t = t_end
            nested_segments.append((seg_start, n_seg, period, blk * 16))
            blk += n_seg
        else:
            t += 2
            t = emit_kv_block(blk, t0=t, is_first=False)
            blk += 1

    local_compute_cycles = t

    # 3-Stage Dragonfly Tree Online-Softmax Merge across all 8 chips -> Chip 0
    stages = [
        [(1, 0), (3, 2), (5, 4), (7, 6)],
        [(2, 0), (6, 4)],
        [(4, 0)],
    ]
    for pairs in stages:
        dsts = [d for _, d in pairs]
        for src, dst in pairs:
            grid.place(src, t, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 4), dst_stream=4, dst_dir_west=1,
            ))
            grid.place(src, t + 2, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst))
            grid.place(dst, t + 8, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 10),
            ))
            grid.place(src, t + 2, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 5), dst_stream=4, dst_dir_west=1,
            ))
            grid.place(src, t + 4, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst))
            grid.place(dst, t + 10, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 11),
            ))
            chip_m[dst], chip_o[dst] = _golden_online_merge(chip_m[dst], chip_o[dst], chip_m[src], chip_o[src])

        t = t + 12
        t = emit_binary(dsts, t, 2, 4, 2, 10, RTL_VXM_MAX_ELEM, 2, 12)
        t = emit_binary(dsts, t, 2, 4, 2, 12, RTL_VXM_SUB, 2, 13)
        t = emit_unary(dsts, t, 2, 13, RTL_VXM_SOFTMAX_EXP, 2, 13)
        t = emit_unary(dsts, t, 2, 13, RTL_VXM_QUANT_CLIP, 2, 13, prec=RTL_PREC_INT8_RNE,
                       imm=encode_vxm_quant_imm(5, False, False, False))
        t = emit_binary(dsts, t, 2, 10, 2, 12, RTL_VXM_SUB, 2, 14)
        t = emit_unary(dsts, t, 2, 14, RTL_VXM_SOFTMAX_EXP, 2, 14)
        t = emit_unary(dsts, t, 2, 14, RTL_VXM_QUANT_CLIP, 2, 14, prec=RTL_PREC_INT8_RNE,
                       imm=encode_vxm_quant_imm(5, False, False, False))
        t = emit_binary(dsts, t, 2, 5, 2, 13, RTL_VXM_VMUL, 2, 15)
        t = emit_unary(dsts, t, 2, 15, RTL_VXM_QUANT_CLIP, 2, 15, prec=RTL_PREC_INT8_RNE,
                       imm=encode_vxm_quant_imm(2, False, False, False))
        t = emit_binary(dsts, t, 2, 11, 2, 14, RTL_VXM_VMUL, 2, 16)
        t = emit_unary(dsts, t, 2, 16, RTL_VXM_QUANT_CLIP, 2, 16, prec=RTL_PREC_INT8_RNE,
                       imm=encode_vxm_quant_imm(2, False, False, False))
        t = emit_binary(dsts, t, 2, 15, 2, 16, RTL_VXM_VADD, 2, 5)
        t = emit_unary(dsts, t, 2, 12, RTL_VXM_QUANT_CLIP, 2, 4, prec=RTL_PREC_INT8_RNE, imm=0)

    merge_cycles = t - local_compute_cycles
    emit_checkpoint(0, 1, t, 2, 4, 0, f"global_max_L{L}", chip_m[0])
    emit_checkpoint(0, 2, t + 6, 2, 5, 0, f"global_attn_out_L{L}", chip_o[0])

    # Finalize + 2-Slot Nested Hardware Loop Compression + Cycle-Exact Equivalence & .gasm Roundtrip Proofs!
    total_cycles, table = grid.finalize(drain_cycles=20)
    compressed: Dict[int, Dict[int, List[GroqVliwInstr]]] = {c: {} for c in range(8)}
    uncomp_cnt, comp_cnt, hw_loops = 0, 0, 0
    for c in range(8):
        for s in range(NUM_SLICES):
            unrolled_s = [table[c][cyc][s] for cyc in range(total_cycles)]
            comp_s, nl = _compress_with_nested_segments(s, unrolled_s, nested_segments)
            verify_compressed_slice_equivalence(s, unrolled_s, comp_s)
            compressed[c][s] = comp_s
            uncomp_cnt += len(unrolled_s)
            comp_cnt += len(comp_s)
            hw_loops += nl

    gasm_text = disassemble_program(compressed)
    reassembled = assemble(gasm_text)
    for c in range(8):
        for s in range(NUM_SLICES):
            if [x.to_hex36() for x in reassembled.imem[c][s]] != [x.to_hex36() for x in compressed[c][s]]:
                raise AssertionError(f"{name}: assembler roundtrip mismatch chip={c} slice={s}")

    expected_commits.sort(key=lambda r: (int(r["cycle"]), int(r["dst_chip"])))
    max_imem = max(len(compressed[c][s]) for c in range(8) for s in range(NUM_SLICES))
    stats = dict(
        name=name,
        operator=f"SplitKV_8Chip_Systolic_FlashAttn_{mode}",
        mode=mode,
        context_len=L,
        blocks_per_chip=blocks_per_chip,
        toks_per_chip=toks_per_chip,
        total_cycles=total_cycles,
        local_compute_cycles=local_compute_cycles,
        tree_merge_cycles=merge_cycles,
        cycles_per_kv_tok=round(total_cycles / L, 3),
        latency_us_at_332mhz=round(total_cycles / 332.0, 2),
        max_compressed_imem_depth=max_imem,
        nested_outer_segments=len(nested_segments),
        hw_loops_emitted=hw_loops,
        imem_compression_ratio=round(uncomp_cnt / max(1, comp_cnt), 2),
        sram_kv_rows_per_chip=toks_per_chip,
        sram_bank3_util_pct=round(toks_per_chip * 100.0 / 1024.0, 2),
        expected_commit_events=len(expected_commits),
        assembler_roundtrip_verified=True,
    )
    return CompiledClusterBinary(
        name=name,
        num_chips=8,
        total_cycles=total_cycles,
        unrolled=table,
        compressed_imem=compressed,
        gasm_text=gasm_text,
        mem_w_init=mem_w_init,
        mem_e_init=mem_e_init,
        expected_commits=expected_commits,
        sram_report=alloc.summary(),
        stats=stats,
    )
