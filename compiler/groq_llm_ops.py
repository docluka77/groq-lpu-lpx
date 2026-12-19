#!/usr/bin/env python3
"""
Extended 8-Chip Programmable 144-bit VLIW Compiler for Modern LLM Operators.

Compiles 6 production LLM operators (zero hardwired FSMs) onto the 8-chip
`groq_programmable_cluster` (64 spatial slices) with full HW-loop compression,
`.gasm` roundtrip verification, and cycle-/bit-exact RTL golden checkpoints:
  1. Prefill Multi-Token Streaming GEMM (B=8 tokens, Dual-MXM weight reuse)
  2. GQA (2:1) + 16-Token Flash-Style Tiled Online-Softmax Causal Attention
  3. MoE Top-2 Router Softmax + 8-Chip Parallel Dual-Expert SwiGLU FFN
  4. Full Hardware LayerNorm (Mean/Sub/Var/RSQRT/Affine) + GeGLU FFN (GELU LUT)
  5. SXM 16x16 Hardware Matrix Transpose (K -> K^T) -> MXM Attention Score Matrix
  6. 8-Chip Dragonfly Collectives: 3-Stage Tree AllReduce-Sum + AllGather
"""
from __future__ import annotations

from typing import Dict, List, Tuple
import numpy as np

from compiler.groq_assembler import assemble, disassemble_program
from compiler.groq_model_compiler import (
    CompiledClusterBinary,
    EightChipScheduleGrid,
    GroqVliwInstr,
    NUM_SLICES,
    RTL_MEM_READ_EAST,
    RTL_MEM_READ_WEST,
    RTL_MEM_WRITE_EAST,
    RTL_MEM_WRITE_WEST,
    RTL_MXM_ACCUM_CLEAR,
    RTL_MXM_LOAD_WEIGHT_B0,
    RTL_MXM_LOAD_WEIGHT_B1,
    RTL_MXM_SWAP_WEIGHT,
    RTL_MXM_SYSTOLIC_EXEC,
    RTL_NIM_ALLREDUCE_ADD,
    RTL_NIM_TX_CHIP2CHIP,
    RTL_PREC_INT8,
    RTL_PREC_INT8_RNE,
    RTL_SXM_BROADCAST_LANE,
    RTL_SXM_PASSTHROUGH,
    RTL_VXM_QUANT_CLIP,
    RTL_VXM_REDUCE_MAX,
    RTL_VXM_REDUCE_SUM,
    RTL_VXM_RMSNORM_RED,
    RTL_VXM_SOFTMAX_EXP,
    RTL_VXM_SUB,
    RTL_VXM_SWIGLU,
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
    compress_slice_with_hw_loops,
    encode_vxm_quant_imm,
    rtl_exp_lut_vec,
    rtl_quant_rne_vec,
    rtl_rsqrt_lut_vec,
    rtl_sat_add_vec,
    rtl_sat_int8,
    rtl_swiglu_vec,
    rtl_vxm_mul_vec,
    rtl_vxm_reduce_max_vec,
    rtl_vxm_reduce_sum_vec,
    rtl_vxm_sub_vec,
    verify_compressed_slice_equivalence,
)

# Additional RTL opcodes matching rtl/groq_pkg.sv
RTL_VXM_GELU_LUT = 5
RTL_VXM_MAX_ELEM = 11
RTL_SXM_TRANSPOSE_LOAD = 10
RTL_SXM_TRANSPOSE_READ = 11

# Exact GELU correction table matching rtl/groq_vxm_slice.sv activation_correction()[4:0]
_GELU_CORR_RANGES = [
    (0, 1, 0), (2, 3, 1), (4, 5, 2), (6, 7, 3), (8, 10, 4),
    (11, 13, 5), (14, 16, 6), (17, 19, 7), (20, 24, 8), (25, 29, 9),
    (30, 37, 10), (38, 59, 11), (60, 70, 10), (71, 79, 9), (80, 87, 8),
    (88, 95, 7), (96, 103, 6), (104, 111, 5), (112, 121, 4), (122, 128, 3),
]
_GELU_CORR = [0] * 129
for _lo, _hi, _val in _GELU_CORR_RANGES:
    for _m in range(_lo, _hi + 1):
        _GELU_CORR[_m] = _val


def rtl_gelu_vec(x: np.ndarray) -> np.ndarray:
    out = np.zeros(x.shape, dtype=np.int8)
    for idx, val in np.ndenumerate(x):
        xi = int(val)
        mag = -xi if xi < 0 else xi
        pos = 0 if xi < 0 else xi
        out[idx] = rtl_sat_int8(pos - _GELU_CORR[mag])
    return out


def rtl_max_elem_vec(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    return np.maximum(a.astype(np.int8), b.astype(np.int8))


def rtl_layernorm_step(x: np.ndarray, gamma: np.ndarray, beta: np.ndarray) -> np.ndarray:
    """Bit-exact Hardware LayerNorm: mean = RNE(sum/16) -> center -> var -> RSQRT -> gamma -> +beta."""
    s_sum = rtl_vxm_reduce_sum_vec(x)
    mean_v = rtl_quant_rne_vec(s_sum.astype(np.int32), 4)
    xc = rtl_vxm_sub_vec(x, mean_v)
    xsq = rtl_vxm_mul_vec(xc, xc)
    vsum = rtl_vxm_reduce_sum_vec(xsq)
    inv_std = rtl_rsqrt_lut_vec(vsum)
    xsc = rtl_vxm_mul_vec(xc, inv_std)
    xg = rtl_vxm_mul_vec(xsc, gamma)
    return rtl_sat_add_vec(xg, beta)


def _finalize_binary(
    name: str,
    grid: EightChipScheduleGrid,
    alloc: SramLifetimeAllocator,
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]],
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]],
    expected_commits: List[Dict[str, object]],
    extra_stats: Dict[str, object],
    drain_cycles: int = 20,
) -> CompiledClusterBinary:
    total_cycles, table = grid.finalize(drain_cycles=drain_cycles)
    compressed: Dict[int, Dict[int, List[GroqVliwInstr]]] = {c: {} for c in range(8)}
    uncomp_cnt, comp_cnt, hw_loops = 0, 0, 0
    for c in range(8):
        for s in range(NUM_SLICES):
            unrolled_s = [table[c][cyc][s] for cyc in range(total_cycles)]
            comp_s, nl = compress_slice_with_hw_loops(s, unrolled_s)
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
        total_cycles=total_cycles,
        max_compressed_imem_depth=max_imem,
        hw_loops_emitted=hw_loops,
        imem_compression_ratio=round(uncomp_cnt / max(1, comp_cnt), 2),
        expected_commit_events=len(expected_commits),
        assembler_roundtrip_verified=True,
        **extra_stats,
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


def _make_helpers(grid: EightChipScheduleGrid, name: str, expected_commits: List[Dict[str, object]]):
    def emit_unary(
        chips: List[int],
        t0: int,
        sb: int,
        sr: int,
        vop: int,
        db: int,
        dr: int,
        prec: int = RTL_PREC_INT8,
        imm: int = 0,
    ) -> int:
        for ch in chips:
            grid.place(ch, t0, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(sb, sr), dst_stream=4, dst_dir_west=0
            ))
            grid.place(ch, t0 + 3, SLICE_VXM, GroqVliwInstr(
                vxm_op=vop, prec_mode=prec, src_stream_a=4, dst_stream=6, dst_dir_west=1, imm16=imm
            ))
            grid.place(ch, t0 + 6, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=22, mem_base_addr=GroqVliwInstr.pack_mem_addr(db, dr)
            ))
        return t0 + 8

    def emit_binary(
        chips: List[int],
        t0: int,
        ab: int,
        ar: int,
        bb: int,
        br: int,
        vop: int,
        db: int,
        dr: int,
        b_sxm_op: int = RTL_SXM_PASSTHROUGH,
        b_sxm_shift: int = 0,
        b_sxm_imm: int = 0,
    ) -> int:
        for ch in chips:
            grid.place(ch, t0, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(bb, br), dst_stream=4, dst_dir_west=0
            ))
            grid.place(ch, t0 + 1, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(ab, ar), dst_stream=4, dst_dir_west=0
            ))
            grid.place(ch, t0 + 2, SLICE_SXM, GroqVliwInstr(
                sxm_op=b_sxm_op, src_stream_a=4, dst_stream=5, dst_dir_west=0,
                sxm_shift_amt=b_sxm_shift, imm16=b_sxm_imm,
            ))
            grid.place(ch, t0 + 4, SLICE_VXM, GroqVliwInstr(
                vxm_op=vop, src_stream_a=4, src_stream_b=5, dst_stream=6, dst_dir_west=1
            ))
            grid.place(ch, t0 + 7, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=22, mem_base_addr=GroqVliwInstr.pack_mem_addr(db, dr)
            ))
        return t0 + 9

    def emit_checkpoint(src_c: int, dst_c: int, t0: int, sb: int, sr: int, rb_row: int, tag: str, vec: np.ndarray) -> int:
        grid.place(src_c, t0, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(sb, sr), dst_stream=3, dst_dir_west=1
        ))
        grid.place(src_c, t0 + 2, SLICE_NIM, GroqVliwInstr(
            nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=dst_c
        ))
        tw = t0 + 14
        grid.place(dst_c, tw, SLICE_MEM_E, GroqVliwInstr(
            mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, rb_row)
        ))
        grid.place(dst_c, tw + 1, SLICE_MEM_E, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, dst_stream=15, dst_dir_west=1, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, rb_row)
        ))
        word_hex = "".join(f"{int(vec[15 - b]) & 0xFF:02x}" for b in range(16))
        expected_commits.append(dict(cycle=tw + 3, dst_chip=dst_c, src_chip=src_c, op=f"{name}_{tag}", data_hex=word_hex))
        return t0 + 6

    return emit_unary, emit_binary, emit_checkpoint


def compile_gqa_flash_attention_16tok(
    name: str,
    q_heads: np.ndarray,   # (2, 16) int8 -> 2 Q-heads sharing 1 KV-head (GQA 2:1)
    k_cache: np.ndarray,   # (16, 16) int8 -> 16-token KV cache split into 4 blocks x 4 tokens
    v_cache: np.ndarray,   # (16, 16) int8 -> 16-token Value cache
) -> CompiledClusterBinary:
    """
    Op 2: Grouped-Query Attention (2 Q-heads sharing 1 KV-head) + 16-Token Flash-Style
    Tiled Online-Softmax Causal Attention across 4 blocks x 4 tokens!
    Runs BOTH Q-heads concurrently on Chips 0 and 1 sharing identical KV SRAM layout,
    updating running max m_new = MAX_ELEM(m_old, m_blk), online rescale factor
    alpha = EXP_LUT(m_old - m_new), and rescaled context accumulation O_new = (O_old*alpha>>6) + O_blk.
    """
    assert q_heads.shape == (2, 16) and k_cache.shape == (16, 16) and v_cache.shape == (16, 16)
    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []
    emit_unary, emit_binary, emit_checkpoint = _make_helpers(grid, name, expected_commits)

    alloc.allocate("q_and_masks", SLICE_MEM_W, 1, 16, 0, -1)
    alloc.allocate("flash_scratch", SLICE_MEM_W, 2, 48, 0, -1)
    alloc.allocate("kv_cache_16tok", SLICE_MEM_W, 3, 32, 0, -1)

    for h in range(2):
        mem_w_init[h][(1, 0)] = q_heads[h].astype(np.int8).copy()
        for ti in range(4):
            m = np.zeros(16, dtype=np.int8)
            m[ti * 4 : (ti + 1) * 4] = 1
            mem_w_init[h][(1, 4 + ti)] = m
        for tok in range(16):
            mem_w_init[h][(3, tok)] = k_cache[tok].astype(np.int8).copy()
            mem_w_init[h][(3, 16 + tok)] = v_cache[tok].astype(np.int8).copy()

    # Golden Online-Softmax FlashAttention across 4 tiles x 4 tokens for each GQA Q-head
    gold_out = []
    for h in range(2):
        qv = q_heads[h].astype(np.int8)
        m_run = None
        o_run = None
        for blk in range(4):
            s_vec = np.zeros(16, dtype=np.int8)
            for ti in range(4):
                sc = rtl_vxm_reduce_sum_vec(rtl_vxm_mul_vec(qv, k_cache[blk * 4 + ti].astype(np.int8)))
                s_vec = rtl_sat_add_vec(s_vec, rtl_vxm_mul_vec(sc, mem_w_init[h][(1, 4 + ti)]))
            m_blk = rtl_vxm_reduce_max_vec(s_vec)
            if blk == 0:
                m_new = m_blk
            else:
                m_new = rtl_max_elem_vec(m_run, m_blk)
            w_blk = rtl_exp_lut_vec(rtl_vxm_sub_vec(s_vec, m_new))
            pvs = []
            for ti in range(4):
                wb = np.full(16, w_blk[ti * 4], dtype=np.int8)
                pvs.append(rtl_vxm_mul_vec(v_cache[blk * 4 + ti].astype(np.int8), wb))
            o_blk = rtl_sat_add_vec(rtl_sat_add_vec(pvs[0], pvs[1]), rtl_sat_add_vec(pvs[2], pvs[3]))
            o_blk_sc = rtl_quant_rne_vec(o_blk.astype(np.int32), 2)
            if blk == 0:
                o_run = o_blk_sc
            else:
                alpha = rtl_exp_lut_vec(rtl_vxm_sub_vec(m_run, m_new))
                # Use hardware VXM_MUL + shift-2 rescale for bounded INT8 online accumulation
                o_prev_sc = rtl_quant_rne_vec(rtl_vxm_mul_vec(o_run, alpha).astype(np.int32), 2)
                o_run = rtl_sat_add_vec(o_prev_sc, o_blk_sc)
            m_run = m_new
        gold_out.append(o_run)

    # Schedule BOTH GQA heads in lockstep on Chips 0 and 1!
    t = 4
    heads = [0, 1]
    for blk in range(4):
        for ti in range(4):
            tok = blk * 4 + ti
            t = emit_binary(heads, t, 1, 0, 3, tok, RTL_VXM_VMUL, 2, 0)
            t = emit_unary(heads, t, 2, 0, RTL_VXM_REDUCE_SUM, 2, 1)
            t = emit_binary(heads, t, 2, 1, 1, 4 + ti, RTL_VXM_VMUL, 2, 4 + ti)
        t = emit_binary(heads, t, 2, 4, 2, 5, RTL_VXM_VADD, 2, 8)
        t = emit_binary(heads, t, 2, 6, 2, 7, RTL_VXM_VADD, 2, 9)
        t = emit_binary(heads, t, 2, 8, 2, 9, RTL_VXM_VADD, 2, 8)         # s_vec -> B2[8]
        t = emit_unary(heads, t, 2, 8, RTL_VXM_REDUCE_MAX, 2, 10)        # m_blk -> B2[10]
        if blk == 0:
            m_new_row = 10
        else:
            t = emit_binary(heads, t, 2, 20, 2, 10, RTL_VXM_MAX_ELEM, 2, 21)  # m_new -> B2[21]
            m_new_row = 21
        t = emit_binary(heads, t, 2, 8, 2, m_new_row, RTL_VXM_SUB, 2, 11)
        t = emit_unary(heads, t, 2, 11, RTL_VXM_SOFTMAX_EXP, 2, 12)      # w_blk -> B2[12]
        for ti in range(4):
            tok = blk * 4 + ti
            t = emit_binary(
                heads, t, 3, 16 + tok, 2, 12, RTL_VXM_VMUL, 2, 14 + ti,
                b_sxm_op=RTL_SXM_BROADCAST_LANE, b_sxm_shift=((ti * 4) << 4),
            )
        t = emit_binary(heads, t, 2, 14, 2, 15, RTL_VXM_VADD, 2, 18)
        t = emit_binary(heads, t, 2, 16, 2, 17, RTL_VXM_VADD, 2, 19)
        t = emit_binary(heads, t, 2, 18, 2, 19, RTL_VXM_VADD, 2, 18)     # o_blk -> B2[18]
        t = emit_unary(
            heads, t, 2, 18, RTL_VXM_QUANT_CLIP, 2, 24,
            prec=RTL_PREC_INT8_RNE, imm=encode_vxm_quant_imm(2, False, False, False),
        )  # o_blk_sc -> B2[24]
        if blk == 0:
            # Store m_run -> B2[20], o_run -> B2[22] via zero-shift copy
            t = emit_unary(heads, t, 2, 10, RTL_VXM_QUANT_CLIP, 2, 20, prec=RTL_PREC_INT8_RNE, imm=0)
            t = emit_unary(heads, t, 2, 24, RTL_VXM_QUANT_CLIP, 2, 22, prec=RTL_PREC_INT8_RNE, imm=0)
        else:
            # alpha = EXP_LUT(m_run - m_new) -> B2[25]
            t = emit_binary(heads, t, 2, 20, 2, 21, RTL_VXM_SUB, 2, 25)
            t = emit_unary(heads, t, 2, 25, RTL_VXM_SOFTMAX_EXP, 2, 25)
            t = emit_binary(heads, t, 2, 22, 2, 25, RTL_VXM_VMUL, 2, 26)
            t = emit_unary(
                heads, t, 2, 26, RTL_VXM_QUANT_CLIP, 2, 26,
                prec=RTL_PREC_INT8_RNE, imm=encode_vxm_quant_imm(2, False, False, False),
            )
            t = emit_binary(heads, t, 2, 26, 2, 24, RTL_VXM_VADD, 2, 22)     # updated o_run -> B2[22]
            t = emit_unary(heads, t, 2, 21, RTL_VXM_QUANT_CLIP, 2, 20, prec=RTL_PREC_INT8_RNE, imm=0)  # m_run <- m_new

    emit_checkpoint(0, 2, t, 2, 22, 0, "gqa_head0_16tok", gold_out[0])
    emit_checkpoint(1, 3, t, 2, 22, 0, "gqa_head1_16tok", gold_out[1])

    return _finalize_binary(
        name, grid, alloc, mem_w_init, mem_e_init, expected_commits,
        extra_stats=dict(operator="GQA_2to1_FlashAttn_16tok", q_heads=2, kv_tokens=16, tiles=4),
    )


def compile_layernorm_geglu_block(
    name: str,
    x_raw: np.ndarray,      # (64,) int8
    ln_gamma: np.ndarray,   # (64,) int8
    ln_beta: np.ndarray,    # (64,) int8
    w_gate: np.ndarray,     # (16, 64) int8
    w_up: np.ndarray,       # (16, 64) int8
    w_down: np.ndarray,     # (16, 16) int8
    quant_shift: int = 5,
) -> CompiledClusterBinary:
    """
    Op 4: Full Hardware LayerNorm (Mean -> Center -> Var -> RSQRT_LUT -> Scale+Beta)
    + Distributed 4-Chip Gate/Up GEMM + Hardware GeGLU (VXM_GELU_LUT * Up)
    + Down-Proj + Residual Add (Gemma-2 / GPT / BERT / ViT core block).
    """
    assert x_raw.shape == (64,) and w_gate.shape == (16, 64) and w_up.shape == (16, 64) and w_down.shape == (16, 16)
    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []
    emit_unary, emit_binary, emit_checkpoint = _make_helpers(grid, name, expected_commits)

    alloc.allocate("wt_w", SLICE_MEM_W, 0, 32, 0, -1)
    alloc.allocate("wt_e", SLICE_MEM_E, 2, 16, 0, -1)
    alloc.allocate("act_ln", SLICE_MEM_W, 1, 16, 0, -1)
    alloc.allocate("scratch", SLICE_MEM_W, 2, 48, 0, -1)

    for c in range(4):
        sk = 16 * c
        mem_w_init[c][(1, 0)] = x_raw[sk : sk + 16].astype(np.int8).copy()
        mem_w_init[c][(1, 1)] = ln_gamma[sk : sk + 16].astype(np.int8).copy()
        mem_w_init[c][(1, 2)] = ln_beta[sk : sk + 16].astype(np.int8).copy()
        mg = w_gate[:, sk : sk + 16].T
        mu = w_up[:, sk : sk + 16].T
        for r in range(16):
            mem_w_init[c][(0, r)] = mg[r].astype(np.int8).copy()
            mem_e_init[c][(2, r)] = mu[r].astype(np.int8).copy()
    md = w_down.T
    for r in range(16):
        mem_w_init[0][(0, 16 + r)] = md[r].astype(np.int8).copy()

    # Preload W_gate/W_up -> B0 on Chips 0..3, W_down -> B1 on Chip 0 (HW-loop compressed)
    for r in range(16):
        for c in range(4):
            grid.place(c, 2 + r, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, r), dst_stream=3, dst_dir_west=0
            ))
            grid.place(c, 6 + r, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r))
            grid.place(c, 2 + r, SLICE_MEM_E, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, r), dst_stream=4, dst_dir_west=1
            ))
            grid.place(c, 4 + r, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=20, imm16=r))
        grid.place(0, 22 + r, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, 16 + r), dst_stream=3, dst_dir_west=0
        ))
        grid.place(0, 26 + r, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_LOAD_WEIGHT_B1, src_stream_b=3, imm16=r))

    # Stage 1: Full Hardware LayerNorm on Chips 0..3 in parallel
    c4 = [0, 1, 2, 3]
    t = 44
    t = emit_unary(c4, t, 1, 0, RTL_VXM_REDUCE_SUM, 2, 0)                      # sum(x)
    t = emit_unary(c4, t, 2, 0, RTL_VXM_QUANT_CLIP, 2, 1, prec=RTL_PREC_INT8_RNE, imm=encode_vxm_quant_imm(4, False, False, False))  # mean = sum/16
    t = emit_binary(c4, t, 1, 0, 2, 1, RTL_VXM_SUB, 2, 2)                      # xc = x - mean
    t = emit_binary(c4, t, 2, 2, 2, 2, RTL_VXM_VMUL, 2, 3)                     # xc^2
    t = emit_unary(c4, t, 2, 3, RTL_VXM_REDUCE_SUM, 2, 4)                      # var_sum
    t = emit_unary(c4, t, 2, 4, RTL_VXM_RMSNORM_RED, 2, 5)                     # inv_std = RSQRT_LUT
    t = emit_binary(c4, t, 2, 2, 2, 5, RTL_VXM_VMUL, 2, 6)                     # xc * inv_std
    t = emit_binary(c4, t, 2, 6, 1, 1, RTL_VXM_VMUL, 2, 7)                     # * gamma
    t = emit_binary(c4, t, 2, 7, 1, 2, RTL_VXM_VADD, 1, 8)                     # + beta -> B1[8]

    ln_shards = {}
    for c in range(4):
        sk = 16 * c
        ln_shards[c] = rtl_layernorm_step(x_raw[sk : sk + 16], ln_gamma[sk : sk + 16], ln_beta[sk : sk + 16])
    emit_checkpoint(0, 4, t, 1, 8, 0, "layernorm_c0", ln_shards[0])

    # Stage 2: 4-Chip Gate/Up Dual-MXM + 2-Hop Tree AllReduce -> Chip 0
    tg = t + 4
    gp, up = {}, {}
    for c in range(4):
        sk = 16 * c
        hv = ln_shards[c].astype(np.int32)
        gp[c] = rtl_quant_rne_vec(w_gate[:, sk : sk + 16].astype(np.int32) @ hv, quant_shift)
        up[c] = rtl_quant_rne_vec(w_up[:, sk : sk + 16].astype(np.int32) @ hv, quant_shift)
        grid.place(c, tg, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 8), dst_stream=2, dst_dir_west=0
        ))
        grid.place(c, tg + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(c, tg + 4, SLICE_MXM_W, GroqVliwInstr(
            mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
        ))
        grid.place(c, tg + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(c, tg + 6, SLICE_MXM_E, GroqVliwInstr(
            mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=2, dst_dir_west=1
        ))
        grid.place(c, tg + 7, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
        ))
        grid.place(c, tg + 9, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, True, True),
        ))
        if c % 2 == 0:
            grid.place(c, tg + 10, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 10)))
            grid.place(c, tg + 12, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 11)))
        else:
            grid.place(c, tg + 11, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1))
            grid.place(c, tg + 13, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1))
    for c in (0, 2):
        grid.place(c, tg + 13, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 10), dst_stream=4, dst_dir_west=1))
        grid.place(c, tg + 15, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 11), dst_stream=4, dst_dir_west=1))
        grid.place(c, tg + 15, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, tg + 17, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, tg + 17, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 12)))
        grid.place(c, tg + 19, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 13)))
    grid.place(2, tg + 18, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 12), dst_stream=4, dst_dir_west=1))
    grid.place(2, tg + 20, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 13), dst_stream=4, dst_dir_west=1))
    grid.place(2, tg + 20, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=0))
    grid.place(2, tg + 22, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=0))
    grid.place(0, tg + 22, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 12), dst_stream=4, dst_dir_west=1))
    grid.place(0, tg + 24, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 13), dst_stream=4, dst_dir_west=1))
    grid.place(0, tg + 24, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=1))
    grid.place(0, tg + 26, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=1))
    grid.place(0, tg + 26, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 14)))
    grid.place(0, tg + 28, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 15)))

    gate_tot = rtl_sat_add_vec(rtl_sat_add_vec(gp[0], gp[1]), rtl_sat_add_vec(gp[2], gp[3]))
    up_tot = rtl_sat_add_vec(rtl_sat_add_vec(up[0], up[1]), rtl_sat_add_vec(up[2], up[3]))

    # Stage 3: Hardware GeGLU (VXM_GELU_LUT(gate) * up) + SWAP_W Down-Proj + Residual
    t = tg + 30
    t = emit_unary([0], t, 2, 14, RTL_VXM_GELU_LUT, 2, 16)
    t = emit_binary([0], t, 2, 16, 2, 15, RTL_VXM_VMUL, 2, 17)
    geglu_g = rtl_vxm_mul_vec(rtl_gelu_vec(gate_tot), up_tot)
    emit_checkpoint(0, 5, t, 2, 17, 0, "geglu_hidden", geglu_g)

    grid.place(0, t + 2, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
    td = t + 4
    grid.place(0, td, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 17), dst_stream=2, dst_dir_west=0))
    grid.place(0, td + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
    grid.place(0, td + 4, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1))
    grid.place(0, td + 7, SLICE_VXM, GroqVliwInstr(
        vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
        imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
    ))
    grid.place(0, td + 10, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 18)))
    t = emit_binary([0], td + 12, 2, 18, 1, 0, RTL_VXM_VADD, 2, 19)
    down_g = rtl_quant_rne_vec(w_down.astype(np.int32) @ geglu_g.astype(np.int32), quant_shift)
    out_g = rtl_sat_add_vec(down_g, x_raw[0:16].astype(np.int8))
    emit_checkpoint(0, 6, t, 2, 19, 0, "layernorm_geglu_out", out_g)

    return _finalize_binary(
        name, grid, alloc, mem_w_init, mem_e_init, expected_commits,
        extra_stats=dict(operator="Hardware_LayerNorm_GeGLU_FFN", dim=64),
    )


def compile_moe_top2_ffn(
    name: str,
    x_in: np.ndarray,        # (64,) int8
    w_router: np.ndarray,    # (16, 16) int8 router projection on x_in[0:16]
    w_gate_a: np.ndarray,    # (16, 64) int8 Expert A gate
    w_up_a: np.ndarray,      # (16, 64) int8 Expert A up
    w_gate_b: np.ndarray,    # (16, 64) int8 Expert B gate
    w_up_b: np.ndarray,      # (16, 64) int8 Expert B up
    quant_shift: int = 5,
) -> CompiledClusterBinary:
    """
    Op 3: Mixture-of-Experts (MoE) Top-2 Router Softmax + 8-Chip Parallel Dual-Expert
    SwiGLU Execution (Chips 0..3 = Expert A, Chips 4..7 = Expert B) + Gated Merge!
    """
    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []
    emit_unary, emit_binary, emit_checkpoint = _make_helpers(grid, name, expected_commits)

    alloc.allocate("wt_w", SLICE_MEM_W, 0, 32, 0, -1)
    alloc.allocate("wt_e", SLICE_MEM_E, 2, 16, 0, -1)
    alloc.allocate("act", SLICE_MEM_W, 1, 8, 0, -1)
    alloc.allocate("scratch", SLICE_MEM_W, 2, 32, 0, -1)

    for c in range(8):
        sk = 16 * (c % 4)
        mem_w_init[c][(1, 0)] = x_in[sk : sk + 16].astype(np.int8).copy()
        wg = w_gate_a if c < 4 else w_gate_b
        wu = w_up_a if c < 4 else w_up_b
        mg = wg[:, sk : sk + 16].T
        mu = wu[:, sk : sk + 16].T
        for r in range(16):
            mem_w_init[c][(0, r)] = mg[r].astype(np.int8).copy()
            mem_e_init[c][(2, r)] = mu[r].astype(np.int8).copy()
    wr_t = w_router.T
    for r in range(16):
        mem_w_init[0][(0, 16 + r)] = wr_t[r].astype(np.int8).copy()

    # Load Expert A/B weights -> B0 on all 8 chips, and Router weights -> B1 on Chip 0
    for r in range(16):
        for c in range(8):
            grid.place(c, 2 + r, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, r), dst_stream=3, dst_dir_west=0))
            grid.place(c, 6 + r, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r))
            grid.place(c, 2 + r, SLICE_MEM_E, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, r), dst_stream=4, dst_dir_west=1))
            grid.place(c, 4 + r, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=20, imm16=r))
        grid.place(0, 22 + r, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, 16 + r), dst_stream=3, dst_dir_west=0))
        grid.place(0, 26 + r, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_LOAD_WEIGHT_B1, src_stream_b=3, imm16=r))

    # Stage 1: Parallel Expert A (Chips 0..3) & Expert B (Chips 4..7) Dual-MXM + 2-Hop AllReduce + SwiGLU!
    t0 = 44
    ga_p, ua_p, gb_p, ub_p = {}, {}, {}, {}
    for c in range(8):
        sk = 16 * (c % 4)
        xv = x_in[sk : sk + 16].astype(np.int32)
        if c < 4:
            ga_p[c] = rtl_quant_rne_vec(w_gate_a[:, sk : sk + 16].astype(np.int32) @ xv, quant_shift)
            ua_p[c] = rtl_quant_rne_vec(w_up_a[:, sk : sk + 16].astype(np.int32) @ xv, quant_shift)
        else:
            gb_p[c] = rtl_quant_rne_vec(w_gate_b[:, sk : sk + 16].astype(np.int32) @ xv, quant_shift)
            ub_p[c] = rtl_quant_rne_vec(w_up_b[:, sk : sk + 16].astype(np.int32) @ xv, quant_shift)
        grid.place(c, t0, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 0), dst_stream=2, dst_dir_west=0))
        grid.place(c, t0 + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(c, t0 + 4, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1))
        grid.place(c, t0 + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(c, t0 + 6, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=2, dst_dir_west=1))
        grid.place(c, t0 + 7, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
        ))
        grid.place(c, t0 + 9, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, True, True),
        ))
        if c % 2 == 0:
            grid.place(c, t0 + 10, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0)))
            grid.place(c, t0 + 12, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1)))
        else:
            grid.place(c, t0 + 11, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1))
            grid.place(c, t0 + 13, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1))

    for c in (0, 2, 4, 6):
        grid.place(c, t0 + 13, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0), dst_stream=4, dst_dir_west=1))
        grid.place(c, t0 + 15, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1), dst_stream=4, dst_dir_west=1))
        grid.place(c, t0 + 15, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, t0 + 17, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, t0 + 17, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2)))
        grid.place(c, t0 + 19, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3)))
    for src_c, dst_c in ((2, 0), (6, 4)):
        grid.place(src_c, t0 + 18, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2), dst_stream=4, dst_dir_west=1))
        grid.place(src_c, t0 + 20, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3), dst_stream=4, dst_dir_west=1))
        grid.place(src_c, t0 + 20, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c))
        grid.place(src_c, t0 + 22, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c))
        grid.place(dst_c, t0 + 22, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2), dst_stream=4, dst_dir_west=1))
        grid.place(dst_c, t0 + 24, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3), dst_stream=4, dst_dir_west=1))
        grid.place(dst_c, t0 + 24, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1))
        grid.place(dst_c, t0 + 26, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1))
        grid.place(dst_c, t0 + 26, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 4)))
        grid.place(dst_c, t0 + 28, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 5)))

    # SwiGLU on both Chip 0 (Expert A) and Chip 4 (Expert B) concurrently!
    t = emit_binary([0, 4], t0 + 30, 2, 4, 2, 5, RTL_VXM_SWIGLU, 2, 6)
    # Transfer Expert B output from Chip 4 -> Chip 0 Bank 2[7]
    grid.place(4, t, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 6), dst_stream=4, dst_dir_west=1))
    grid.place(4, t + 2, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=0))
    grid.place(0, t + 8, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 7)))

    # Stage 2: Chip 0 Router Linear (SWAP_W -> B1) + Softmax Gating + Top-2 Weighted Merge!
    grid.place(0, t, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
    tr = t + 10
    grid.place(0, tr, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 0), dst_stream=2, dst_dir_west=0))
    grid.place(0, tr + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
    grid.place(0, tr + 4, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1))
    grid.place(0, tr + 7, SLICE_VXM, GroqVliwInstr(
        vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
        imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
    ))
    grid.place(0, tr + 10, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 8)))
    t = emit_unary([0], tr + 12, 2, 8, RTL_VXM_REDUCE_MAX, 2, 9)
    t = emit_binary([0], t, 2, 8, 2, 9, RTL_VXM_SUB, 2, 9)
    t = emit_unary([0], t, 2, 9, RTL_VXM_SOFTMAX_EXP, 2, 10)  # router_w[0..15] -> B2[10]
    # Scale router_w by >>4 (keep gate weights in 0..7 to avoid INT8 saturation)
    t = emit_unary([0], t, 2, 10, RTL_VXM_QUANT_CLIP, 2, 10, prec=RTL_PREC_INT8_RNE, imm=encode_vxm_quant_imm(4, False, False, False))
    # Weighted Expert A (lane 0 gate) & Expert B (lane 1 gate) via SXM_BROADCAST_LANE
    t = emit_binary([0], t, 2, 6, 2, 10, RTL_VXM_VMUL, 2, 11, b_sxm_op=RTL_SXM_BROADCAST_LANE, b_sxm_shift=(0 << 4))
    t = emit_binary([0], t, 2, 7, 2, 10, RTL_VXM_VMUL, 2, 12, b_sxm_op=RTL_SXM_BROADCAST_LANE, b_sxm_shift=(1 << 4))
    t = emit_binary([0], t, 2, 11, 2, 12, RTL_VXM_VADD, 2, 13)

    exp_a = rtl_swiglu_vec(
        rtl_sat_add_vec(rtl_sat_add_vec(ga_p[0], ga_p[1]), rtl_sat_add_vec(ga_p[2], ga_p[3])),
        rtl_sat_add_vec(rtl_sat_add_vec(ua_p[0], ua_p[1]), rtl_sat_add_vec(ua_p[2], ua_p[3])),
    )
    exp_b = rtl_swiglu_vec(
        rtl_sat_add_vec(rtl_sat_add_vec(gb_p[4], gb_p[5]), rtl_sat_add_vec(gb_p[6], gb_p[7])),
        rtl_sat_add_vec(rtl_sat_add_vec(ub_p[4], ub_p[5]), rtl_sat_add_vec(ub_p[6], ub_p[7])),
    )
    r_logits = rtl_quant_rne_vec(w_router.astype(np.int32) @ x_in[0:16].astype(np.int32), quant_shift)
    r_probs = rtl_quant_rne_vec(rtl_exp_lut_vec(rtl_vxm_sub_vec(r_logits, rtl_vxm_reduce_max_vec(r_logits))).astype(np.int32), 4)
    moe_out = rtl_sat_add_vec(
        rtl_vxm_mul_vec(exp_a, np.full(16, r_probs[0], dtype=np.int8)),
        rtl_vxm_mul_vec(exp_b, np.full(16, r_probs[1], dtype=np.int8)),
    )
    emit_checkpoint(0, 1, t, 2, 10, 0, "router_probs", r_probs)
    emit_checkpoint(0, 2, t + 6, 2, 13, 0, "moe_top2_out", moe_out)

    return _finalize_binary(
        name, grid, alloc, mem_w_init, mem_e_init, expected_commits,
        extra_stats=dict(operator="MoE_Top2_DualExpert_8Chip_SwiGLU", num_experts_active=2, dim=64),
    )


def compile_sxm_transpose_kt_attn(
    name: str,
    q_mat: np.ndarray,   # (4, 16) int8 -> 4 query vectors/heads
    k_mat: np.ndarray,   # (16, 16) int8 -> 16 cached Key tokens (row = token, col = head_dim)
    quant_shift: int = 4,
) -> CompiledClusterBinary:
    """
    Op 5: SXM 16x16 Hardware Matrix Transpose (K -> K^T) streaming directly into MXM_W B0
    with ZERO SRAM round-trip, followed by 4x16 systolic Attention Score Matrix Q @ K^T!
    """
    assert q_mat.shape == (4, 16) and k_mat.shape == (16, 16)
    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []
    _, _, emit_checkpoint = _make_helpers(grid, name, expected_commits)

    alloc.allocate("k_rows", SLICE_MEM_W, 1, 24, 0, -1)
    alloc.allocate("scores_out", SLICE_MEM_W, 2, 16, 0, -1)
    for r in range(16):
        mem_w_init[0][(1, r)] = k_mat[r].astype(np.int8).copy()
    for b in range(4):
        mem_w_init[0][(1, 16 + b)] = q_mat[b].astype(np.int8).copy()

    # Step 1: Load 16 rows of K into SXM 16x16 transpose buffer (t=2..17 -> SXM t=4..19)
    for r in range(16):
        grid.place(0, 2 + r, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, r), dst_stream=4, dst_dir_west=0
        ))
        grid.place(0, 4 + r, SLICE_SXM, GroqVliwInstr(
            sxm_op=RTL_SXM_TRANSPOSE_LOAD, src_stream_a=4, imm16=(r << 4)
        ))

    # Step 2: Stream 16 transposed columns K^T directly from SXM_TRANSPOSE_READ -> MXM_W LOAD_WEIGHT_B0!
    t_rd = 21
    for col in range(16):
        grid.place(0, t_rd + col, SLICE_SXM, GroqVliwInstr(
            sxm_op=RTL_SXM_TRANSPOSE_READ, dst_stream=3, dst_dir_west=0, imm16=(col << 4)
        ))
        grid.place(0, t_rd + 3 + col, SLICE_MXM_W, GroqVliwInstr(
            mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=col
        ))

    # Step 3: Stream 4 Query vectors Q[0..3] through MXM_W to produce full 4x16 Attention Score Matrix!
    t_q = t_rd + 22
    for b in range(4):
        tb = t_q + b * 14
        grid.place(0, tb, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 16 + b), dst_stream=2, dst_dir_west=0
        ))
        grid.place(0, tb + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(0, tb + 4, SLICE_MXM_W, GroqVliwInstr(
            mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
        ))
        grid.place(0, tb + 7, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
        ))
        grid.place(0, tb + 10, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, b)
        ))
        score_row = rtl_quant_rne_vec(k_mat.astype(np.int32) @ q_mat[b].astype(np.int32), quant_shift)
        emit_checkpoint(0, 1 + b, tb + 12, 2, b, 0, f"attn_score_q{b}", score_row)

    return _finalize_binary(
        name, grid, alloc, mem_w_init, mem_e_init, expected_commits,
        extra_stats=dict(operator="SXM_16x16_Transpose_KT_MXM_AttnScore", queries=4, keys=16, head_dim=16),
    )


def compile_collective_allreduce_allgather_8chip(
    name: str,
    shards: np.ndarray,   # (8, 16) int8 -> 1 vector per chip
) -> CompiledClusterBinary:
    """
    Op 6: 8-Chip Dragonfly Collective Communications Benchmark:
      Part A: 3-Stage Binary Tree AllReduce-Sum across all 8 chips (28 cycles!)
      Part B: 8-Chip Collision-Free AllGather (all 8 shards collected & verified)
    """
    assert shards.shape == (8, 16)
    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []
    _, _, emit_checkpoint = _make_helpers(grid, name, expected_commits)

    alloc.allocate("shard_in", SLICE_MEM_W, 1, 4, 0, -1)
    alloc.allocate("ar_scratch", SLICE_MEM_W, 2, 8, 0, -1)
    for c in range(8):
        mem_w_init[c][(1, 0)] = shards[c].astype(np.int8).copy()

    # Part A: 3-Stage 8-Chip Binary Tree AllReduce-Sum (t=4..32 -> 28 cycles total!)
    # Stage 1: odd -> even (1->0, 3->2, 5->4, 7->6)
    for c in (1, 3, 5, 7):
        grid.place(c, 4, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 0), dst_stream=4, dst_dir_west=1))
        grid.place(c, 6, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=c - 1))
    for c in (0, 2, 4, 6):
        grid.place(c, 8, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 0), dst_stream=4, dst_dir_west=1))
        grid.place(c, 10, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, 12, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0)))

    # Stage 2: 2->0, 6->4
    for src_c, dst_c in ((2, 0), (6, 4)):
        grid.place(src_c, 14, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0), dst_stream=4, dst_dir_west=1))
        grid.place(src_c, 16, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c))
        grid.place(dst_c, 18, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0), dst_stream=4, dst_dir_west=1))
        grid.place(dst_c, 20, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1))
        grid.place(dst_c, 22, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1)))

    # Stage 3: 4->0 -> Final 8-chip sum at Bank2[2] on Chip 0!
    grid.place(4, 24, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1), dst_stream=4, dst_dir_west=1))
    grid.place(4, 26, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=0))
    grid.place(0, 28, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1), dst_stream=4, dst_dir_west=1))
    grid.place(0, 30, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=1))
    grid.place(0, 32, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2)))

    s01 = rtl_sat_add_vec(shards[0], shards[1])
    s23 = rtl_sat_add_vec(shards[2], shards[3])
    s45 = rtl_sat_add_vec(shards[4], shards[5])
    s67 = rtl_sat_add_vec(shards[6], shards[7])
    ar_gold = rtl_sat_add_vec(rtl_sat_add_vec(s01, s23), rtl_sat_add_vec(s45, s67))
    emit_checkpoint(0, 7, 34, 2, 2, 0, "allreduce8_sum", ar_gold)

    # Part B: 8-Chip Collision-Free AllGather (all 8 chips shift shards to (c+1)%8 in 1 simultaneous wave!)
    t_ag = 56
    for c in range(8):
        dst_c = (c + 1) % 8
        emit_checkpoint(c, dst_c, t_ag, 1, 0, 1, f"allgather_c{c}_to_c{dst_c}", shards[c].astype(np.int8))

    return _finalize_binary(
        name, grid, alloc, mem_w_init, mem_e_init, expected_commits,
        extra_stats=dict(operator="Collective_8Chip_AllReduce_AllGather", allreduce_cycles=28, allgather_wave_bytes=128),
    )
