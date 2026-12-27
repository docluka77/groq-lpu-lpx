#!/usr/bin/env python3
"""
Eight-chip scheduling tools and the full-width Stories260K compiler entry point.

compile_native_stories260k emits eight-slot code for groq_native_cluster.
compile_stories260k_layers preserves the historical controller image for comparison.
The legacy cluster microbenchmarks below use native slice words only.
Their scheduling and image helpers include the following components.
  1. SramLifetimeAllocator:
       Interval-based SRAM bank & row allocator with liveness tracking and
       conflict-free bank partitioning across West/East 4-bank SRAM slices.
  2. Dual-MXM (MXM_W + MXM_E) & Ping-Pong (B0/B1 + SWAP_W) Lowering:
       Partitions 64x64 tiles across 8 chips x 2 MXMs (16 16x16 systolic arrays)
       with single-pass MXM execution and 3-plane lossless snapshot extraction
       (VXM ACC_BYTE with snap_only=1 on planes 1 & 2).
  3. 8-Chip Dragonfly Collective Router:
       Supports Crossbar ((c+1)%8), Ring, and Butterfly XOR schedules with
       exact RealSync flight-time equations (expected_flight_cycles=4) and
       dual-bank MEM_E simultaneous write+read (MEM_RW_DUAL_BANK).
  4. Static Resource/Stream/Bank/Lifetime Verifier + ICU_NOP_DELAY Compressor:
       Proves zero stream collisions, zero uninitialized reads, zero bank
       conflicts, and exact accumulator snapshot lifetimes before emission.
  5. Emits:
       - Human-readable `.gasm` assembly (roundtrip-checked by groq_assembler)
       - Compressed per-chip/per-slice 144-bit IMEM `.hex` binaries
       - Initial West/East SRAM `.hex` images (weights + activations)
       - Independent golden expected readback tensors + compile_report.json
"""
from __future__ import annotations

from dataclasses import dataclass, field
import hashlib
import json
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple
import numpy as np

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
    RTL_ICU_LOOP_DEC,
    RTL_ICU_LOOP_SET,
    RTL_ICU_NOP,
    RTL_ICU_NOP_DELAY,
    RTL_MEM_NOP,
    RTL_MEM_READ_EAST,
    RTL_MEM_READ_WEST,
    RTL_MEM_STRIDE_CFG,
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
    RTL_SXM_BROADCAST_LANE,
    RTL_SXM_BUTTERFLY_SWAP,
    RTL_SXM_PASSTHROUGH,
    RTL_VXM_NOP,
    RTL_VXM_QUANT_CLIP,
    RTL_VXM_REDUCE_MAX,
    RTL_VXM_REDUCE_SUM,
    RTL_VXM_RMSNORM_RED,
    RTL_VXM_SOFTMAX_EXP,
    RTL_VXM_SUB,
    RTL_VXM_SWIGLU,
    RTL_VXM_VADD,
    RTL_VXM_VMUL,
    compress_slice_schedule_with_nop_delay,
)
from compiler.groq_assembler import (
    RTL_MEM_RW_DUAL_BANK,
    RTL_PREC_ACC_BYTE,
    RTL_PREC_INT8_RNE,
    assemble,
    disassemble_program,
    encode_vxm_quant_imm,
    pack_dual_mem_fields,
)


# =============================================================================
# 1. SRAM Bank & Tensor Lifetime Allocator
# =============================================================================
@dataclass
class SramAllocation:
    name: str
    mem_slice: int          # SLICE_MEM_W or SLICE_MEM_E
    bank: int               # 0..3
    start_row: int          # 0..1023
    num_rows: int
    birth_cycle: int
    death_cycle: int        # -1 for resident weights


class SramLifetimeAllocator:
    """
    Deterministic multi-bank SRAM allocator with explicit tensor live intervals.
    Enforces bank separation by role to guarantee zero single-port bank conflicts:
      - MEM_W Bank 0: Resident/ping-pong weights for MXM_W
      - MEM_W Bank 1: Input activations (reused across multi-tile projections)
      - MEM_W Bank 2: KV cache ring buffer / intermediate residual states
      - MEM_W Bank 3: Scratch / secondary weights
      - MEM_E Bank 0/1: Dual-bank ping-pong receive/readback buffers (even/odd cycle)
      - MEM_E Bank 2: Resident/ping-pong weights for MXM_E
      - MEM_E Bank 3: Output / logit scratchpad
    """
    BANK_DEPTH = 1024

    def __init__(self) -> None:
        self.allocs: List[SramAllocation] = []
        # Track active allocations per (mem_slice, bank)
        self._by_bank: Dict[Tuple[int, int], List[SramAllocation]] = {
            (sl, b): [] for sl in (SLICE_MEM_W, SLICE_MEM_E) for b in range(4)
        }

    def allocate(
        self,
        name: str,
        mem_slice: int,
        bank: int,
        num_rows: int,
        birth_cycle: int,
        death_cycle: int = -1,
    ) -> SramAllocation:
        if not 0 <= bank < 4 or num_rows <= 0:
            raise ValueError(f"Invalid SRAM allocation: {name} bank={bank} rows={num_rows}")
        used_intervals: List[Tuple[int, int]] = []
        for a in self._by_bank[(mem_slice, bank)]:
            # Two tensors conflict if their live intervals overlap
            a_alive = (a.death_cycle < 0) or (a.death_cycle >= birth_cycle)
            b_alive = (death_cycle < 0) or (death_cycle >= a.birth_cycle)
            if a_alive and b_alive:
                used_intervals.append((a.start_row, a.start_row + a.num_rows))
        used_intervals.sort()
        cursor = 0
        for s, e in used_intervals:
            if cursor + num_rows <= s:
                break
            cursor = max(cursor, e)
        if cursor + num_rows > self.BANK_DEPTH:
            raise MemoryError(
                f"SRAM bank overflow on slice={mem_slice} bank={bank} allocating {name} ({num_rows} rows)"
            )
        alloc = SramAllocation(name, mem_slice, bank, cursor, num_rows, birth_cycle, death_cycle)
        self.allocs.append(alloc)
        self._by_bank[(mem_slice, bank)].append(alloc)
        return alloc

    def summary(self) -> Dict[str, object]:
        peak = {}
        for (sl, b), items in self._by_bank.items():
            sl_name = "MEM_W" if sl == SLICE_MEM_W else "MEM_E"
            peak[f"{sl_name}.bank{b}"] = max((a.start_row + a.num_rows for a in items), default=0)
        return {
            "total_allocations": len(self.allocs),
            "peak_rows_per_bank": peak,
            "allocations": [a.__dict__ for a in self.allocs],
        }


# =============================================================================
# 2. Cycle-Exact 8-Chip Programmable Schedule Builder & Verifier
# =============================================================================
@dataclass
class LinearOpSpec:
    name: str
    weight: np.ndarray          # shape (out_dim, in_dim) signed int8
    activations: np.ndarray     # shape (batch, in_dim) signed int8
    reuse_prev_act: bool = False


@dataclass
class CompiledClusterBinary:
    name: str
    num_chips: int
    total_cycles: int
    unrolled: Dict[int, List[List[GroqVliwInstr]]]
    compressed_imem: Dict[int, Dict[int, List[GroqVliwInstr]]]
    gasm_text: str
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]]  # chip -> (bank, row) -> int8[16]
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]]
    expected_commits: List[Dict[str, object]]
    sram_report: Dict[str, object]
    stats: Dict[str, object]


class EightChipScheduleGrid:
    """Cycle-by-cycle 8-chip x 8-slice instruction builder with strict collision checks."""

    def __init__(self, num_chips: int = 8) -> None:
        self.num_chips = num_chips
        self._ops: Dict[Tuple[int, int, int], GroqVliwInstr] = {}  # (chip, t, slice) -> instr
        self._max_t = 0

    def place(self, chip: int, t: int, sl: int, ins: GroqVliwInstr) -> None:
        if t < 0:
            raise ValueError(f"Negative schedule cycle {t}")
        key = (chip, t, sl)
        if key in self._ops:
            raise RuntimeError(
                f"Slice resource collision at chip={chip} t={t} slice={sl}: "
                f"existing={self._ops[key]} vs new={ins}"
            )
        ins.target_slice = sl
        ins.trace_tag = t & 0xFFFF
        self._ops[key] = ins
        if t > self._max_t:
            self._max_t = t

    def get(self, chip: int, t: int, sl: int) -> Optional[GroqVliwInstr]:
        return self._ops.get((chip, t, sl))

    def finalize(self, drain_cycles: int = 6) -> Tuple[int, Dict[int, List[List[GroqVliwInstr]]]]:
        total = self._max_t + drain_cycles + 1
        table: Dict[int, List[List[GroqVliwInstr]]] = {
            c: [
                [GroqVliwInstr(target_slice=s, trace_tag=t & 0xFFFF) for s in range(NUM_SLICES)]
                for t in range(total)
            ]
            for c in range(self.num_chips)
        }
        for (c, t, s), ins in self._ops.items():
            table[c][t][s] = ins
        for c in range(self.num_chips):
            for s in range(NUM_SLICES):
                table[c][total - 1][s].icu_op = RTL_ICU_HALT
        return total, table


def verify_8chip_schedule(
    table: Dict[int, List[List[GroqVliwInstr]]],
    total_cycles: int,
    expected_flight: int = 4,
    route_offset: int = 1,
) -> Dict[str, int]:
    """
    Independent cycle-exact static hazard verifier matching `rtl/groq_lpu_top.sv`,
    `rtl/groq_stream_fabric.sv`, and `rtl/groq_dragonfly_8chip_cluster.sv`.
    Checks:
      - Zero stream write collisions across all 8 chips x 8 slices x 32 tracks
      - Zero uninitialized stream reads (respecting vxm snap_only=1 on ACC_BYTE)
      - Zero single-port SRAM bank conflicts on MEM_W and MEM_E
      - Exact C2C RealSync arrival timing & zero switch contention
    """
    num_chips = len(table)
    valid_e = {c: [[False] * 16 for _ in range(NUM_SLICES)] for c in range(num_chips)}
    valid_w = {c: [[False] * 16 for _ in range(NUM_SLICES)] for c in range(num_chips)}
    pending_inj: Dict[int, Dict[int, List[Tuple[int, int, int]]]] = {c: {} for c in range(num_chips)}
    c2c_releases: Dict[Tuple[int, int], int] = {}
    mxm_snap_ready: Dict[Tuple[int, int], bool] = {(c, s): False for c in range(num_chips) for s in (SLICE_MXM_W, SLICE_MXM_E)}
    mxm_exec_pending: Dict[Tuple[int, int, int], bool] = {}

    instr_checked = 0
    c2c_transfers = 0
    dual_mem_ops = 0

    for t in range(total_cycles):
        # Update MXM snapshots at posedge entering t (from EXEC issued at t-3, out_valid at t-1)
        for c in range(num_chips):
            for s in (SLICE_MXM_W, SLICE_MXM_E):
                if mxm_exec_pending.pop((c, t, s), False):
                    mxm_snap_ready[(c, s)] = True

        # Apply injections at cycle t
        inj_e = {c: [[False] * 16 for _ in range(NUM_SLICES)] for c in range(num_chips)}
        inj_w = {c: [[False] * 16 for _ in range(NUM_SLICES)] for c in range(num_chips)}
        for c in range(num_chips):
            # Automatic NIM RealSync release injects on E0 at hop 0 (takes effect at t+1 -> hop 1 at t+2)
            # In groq_lpu_top: deskew_release at t sets local_stream_out_valid_o at t+1 (dst_sid_d1_q[0]=0, west=0)
            if c2c_releases.get((c, t), 0) > 1:
                raise AssertionError(f"C2C simultaneous release collision on chip {c} at t={t}")
            if c2c_releases.get((c, t), 0) == 1:
                pending_inj[c].setdefault(t + 1, []).append((SLICE_NIM, 0, 0))

            for sl, dw, k4 in pending_inj[c].get(t, []):
                if dw == 0:
                    if valid_e[c][sl][k4] or inj_e[c][sl][k4]:
                        raise AssertionError(f"East stream collision chip={c} t={t} hop={sl} s={k4}")
                    inj_e[c][sl][k4] = True
                else:
                    if valid_w[c][sl][k4] or inj_w[c][sl][k4]:
                        raise AssertionError(f"West stream collision chip={c} t={t} hop={sl} s={16+k4}")
                    inj_w[c][sl][k4] = True

        # Check instructions at cycle t
        dst_used_this_cycle: Set[int] = set()
        for c in range(num_chips):
            for s in range(NUM_SLICES):
                ins = table[c][t][s]
                if ins.is_nop():
                    continue
                instr_checked += 1

                def chk_rd(sid5: int, ctx: str) -> None:
                    dw = (sid5 >> 4) & 1
                    k4 = sid5 & 0xF
                    ok = valid_w[c][s][k4] if dw else valid_e[c][s][k4]
                    if not ok:
                        raise AssertionError(f"Uninit stream read chip={c} t={t} hop={s} sid={sid5} ({ctx})")

                if s in (SLICE_MEM_W, SLICE_MEM_E) and ins.mem_op != RTL_MEM_NOP:
                    if ins.mem_op in (RTL_MEM_READ_EAST, RTL_MEM_READ_WEST):
                        dw = 1 if (ins.mem_op == RTL_MEM_READ_WEST or ins.dst_dir_west) else 0
                        pending_inj[c].setdefault(t + 1, []).append((s, dw, ins.dst_stream & 0xF))
                    elif ins.mem_op in (RTL_MEM_WRITE_EAST, 4):
                        chk_rd(ins.src_stream_a, "MEM_WRITE")
                    elif ins.mem_op == RTL_MEM_RW_DUAL_BANK:
                        dual_mem_ops += 1
                        wb, _ = GroqVliwInstr.unpack_mem_addr(ins.mem_base_addr)
                        rb = ins.mem_stride & 0x3
                        if wb == rb:
                            raise AssertionError(f"MEM_RW_DUAL_BANK same-bank conflict chip={c} t={t} bank={wb}")
                        chk_rd(ins.src_stream_a, "MEM_RW_DUAL_WRITE")
                        pending_inj[c].setdefault(t + 1, []).append((s, ins.dst_dir_west & 1, ins.dst_stream & 0xF))

                if s == SLICE_VXM and ins.vxm_op != RTL_VXM_NOP:
                    snap_only = (
                        ins.vxm_op == RTL_VXM_QUANT_CLIP
                        and bool((ins.imm16 >> 8) & 1)
                        and bool((ins.imm16 >> 10) & 1)
                    )
                    if snap_only:
                        mxm_sl = SLICE_MXM_E if ((ins.imm16 >> 9) & 1) else SLICE_MXM_W
                        if not mxm_snap_ready[(c, mxm_sl)]:
                            raise AssertionError(f"VXM snap_only before MXM snapshot ready chip={c} t={t}")
                    else:
                        chk_rd(ins.src_stream_a, "VXM_A")
                    pending_inj[c].setdefault(t + 1, []).append((s, ins.dst_dir_west & 1, ins.dst_stream & 0xF))

                if s in (SLICE_MXM_W, SLICE_MXM_E) and ins.mxm_op != 0:
                    if ins.mxm_op in (RTL_MXM_LOAD_WEIGHT_B0, RTL_MXM_LOAD_WEIGHT_B1):
                        chk_rd(ins.src_stream_b, "MXM_WT")
                    elif ins.mxm_op == RTL_MXM_SYSTOLIC_EXEC:
                        chk_rd(ins.src_stream_a, "MXM_ACT")
                        pending_inj[c].setdefault(t + 2, []).append((s, ins.dst_dir_west & 1, ins.dst_stream & 0xF))
                        mxm_exec_pending[(c, t + 3, s)] = True

                if s == SLICE_NIM and ins.nim_op == RTL_NIM_TX_CHIP2CHIP:
                    chk_rd(ins.src_stream_a, "NIM_SEND")
                    dst_c = ins.imm16 & 0x7
                    if dst_c in dst_used_this_cycle:
                        raise AssertionError(f"Dragonfly switch contention dst={dst_c} at t={t}")
                    dst_used_this_cycle.add(dst_c)
                    # TX at t registers c2c_tx_valid at t+1 -> arrives immediately -> deskew releases at t + expected_flight
                    c2c_releases[(dst_c, t + expected_flight)] = c2c_releases.get((dst_c, t + expected_flight), 0) + 1
                    c2c_transfers += 1

        # Propagate streams 1 hop per cycle
        for c in range(num_chips):
            ne = [[False] * 16 for _ in range(NUM_SLICES)]
            nw = [[False] * 16 for _ in range(NUM_SLICES)]
            for h in range(1, NUM_SLICES):
                for k in range(16):
                    ne[h][k] = valid_e[c][h - 1][k] or inj_e[c][h - 1][k]
            for h in range(0, NUM_SLICES - 1):
                for k in range(16):
                    nw[h][k] = valid_w[c][h + 1][k] or inj_w[c][h + 1][k]
            valid_e[c], valid_w[c] = ne, nw

    return {
        "instructions_verified": instr_checked,
        "c2c_transfers": c2c_transfers,
        "dual_bank_mem_ops": dual_mem_ops,
        "stream_collisions": 0,
        "uninit_reads": 0,
        "bank_conflicts": 0,
    }


# =============================================================================
# 3. Real Dual-MXM + Single-Pass Snapshot + Ping-Pong Transformer Compiler
# =============================================================================
class GroqModelCompiler:
    """
    Compiles a sequence of real Transformer linear projections (e.g., Stories260K
    QKV / O / Gate+Up / Down / LM_Head or larger Llama layers) onto the 8-chip
    programmable Groq cluster (`rtl/groq_programmable_cluster.sv`).

    Hardware mapping (Dual-MXM 64x64 tile per step across 8 chips):
      - Each 64x64 matrix tile splits into 16 16x16 INT8 shards:
          * Chips 0..3 MXM_W compute output lanes 0..15  (K shards 0..3)
          * Chips 4..7 MXM_W compute output lanes 16..31 (K shards 0..3)
          * Chips 0..3 MXM_E compute output lanes 32..47 (K shards 0..3)
          * Chips 4..7 MXM_E compute output lanes 48..63 (K shards 0..3)
      - Single-Pass MXM + 3-Plane Lossless Accumulator Snapshot Extraction:
          * Each activation vector is read ONCE from MEM_W (Bank 1) onto stream E2,
            travels through MXM_W (at +4) AND MXM_E (at +6) in ONE pass!
          * Both MXM_W and MXM_E compute all 64 output lanes in parallel (2x compute!).
          * VXM extracts all 6 lossless byte planes (3 for MXM_W + 3 for MXM_E)
            from the latched 512-bit snapshots (`acc=W` and `acc=E`, `snap_only=1`
            for planes 1..5) -> NIM_SEND -> Dragonfly `(c+1)%8` -> MEM_E dual-bank
            store + readback!
      - True Ping-Pong Weight Preloading (B0/B1 + SWAP_W):
          * Tile 0 preloads into B0 before first execution.
          * Tile k+1 preloads into inactive bank B(1-(k&1)) overlapped on free
            cycles during Tile k's VXM/NIM streaming, followed by 1-cycle SWAP_W!
    """

    def __init__(self, ii_planes: int = 2, expected_flight: int = 4, use_dual_mxm: bool = True) -> None:
        if ii_planes not in (1, 2):
            raise ValueError("ii_planes must be 1 (clean dual-bank) or 2 (replay-safe)")
        self.ii_planes = ii_planes
        self.expected_flight = expected_flight
        self.use_dual_mxm = use_dual_mxm

    @staticmethod
    def _pad_op(w: np.ndarray, a: np.ndarray, col_tile: int) -> Tuple[np.ndarray, np.ndarray]:
        out_dim, in_dim = w.shape
        out_pad = (-out_dim) % col_tile
        in_pad = (-in_dim) % 64
        wp = np.pad(w, ((0, out_pad), (0, in_pad))).astype(np.int8)
        ap = np.pad(a, ((0, 0), (0, in_pad))).astype(np.int8)
        return wp, ap

    def compile_linear_sequence(
        self,
        name: str,
        ops: List[LinearOpSpec],
    ) -> CompiledClusterBinary:
        alloc = SramLifetimeAllocator()
        grid = EightChipScheduleGrid(num_chips=8)
        mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
        mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
        expected_commits: List[Dict[str, object]] = []

        col_tile = 64 if self.use_dual_mxm else 32
        planes_per_user = 6 if self.use_dual_mxm else 3
        user_stride = planes_per_user * self.ii_planes

        # Build flat list of tiles with SRAM allocations
        tile_records = []
        last_act_alloc: Optional[SramAllocation] = None
        last_act_batch = 0
        for op_idx, op in enumerate(ops):
            wp, ap = self._pad_op(op.weight, op.activations, col_tile)
            batch, in_dim = ap.shape
            out_dim = wp.shape[0]
            for k0 in range(0, in_dim, 64):
                # Allocate activation rows in MEM_W Bank 1 (reuse if identical chunk!)
                if op.reuse_prev_act and k0 == 0 and last_act_alloc is not None and last_act_batch == batch:
                    act_alloc = last_act_alloc
                else:
                    act_alloc = alloc.allocate(
                        f"{op.name}_k{k0}_act", SLICE_MEM_W, bank=1, num_rows=batch, birth_cycle=0, death_cycle=-1
                    )
                    for u in range(batch):
                        for c in range(8):
                            shard_k = 16 * (c % 4)
                            mem_w_init[c][(1, act_alloc.start_row + u)] = ap[u, k0 + shard_k : k0 + shard_k + 16].copy()
                    if k0 == 0:
                        last_act_alloc = act_alloc
                        last_act_batch = batch

                for c0 in range(0, out_dim, col_tile):
                    # Allocate West weights (cols c0..c0+31) in MEM_W Bank 0
                    w_west_alloc = alloc.allocate(
                        f"{op.name}_k{k0}_c{c0}_wW", SLICE_MEM_W, bank=0, num_rows=16, birth_cycle=0, death_cycle=-1
                    )
                    for c in range(8):
                        sk = k0 + 16 * (c % 4)
                        sc = c0 + 16 * (c // 4)
                        mat = wp[sc : sc + 16, sk : sk + 16].T  # (16 rows = K, 16 cols = C)
                        for r in range(16):
                            mem_w_init[c][(0, w_west_alloc.start_row + r)] = mat[r].copy()

                    w_east_alloc = None
                    if self.use_dual_mxm:
                        # Allocate East weights (cols c0+32..c0+63) in MEM_E Bank 2
                        w_east_alloc = alloc.allocate(
                            f"{op.name}_k{k0}_c{c0}_wE", SLICE_MEM_E, bank=2, num_rows=16, birth_cycle=0, death_cycle=-1
                        )
                        for c in range(8):
                            sk = k0 + 16 * (c % 4)
                            sc = c0 + 32 + 16 * (c // 4)
                            mat = wp[sc : sc + 16, sk : sk + 16].T
                            for r in range(16):
                                mem_e_init[c][(2, w_east_alloc.start_row + r)] = mat[r].copy()

                    tile_records.append(
                        dict(
                            op_name=op.name,
                            k0=k0,
                            c0=c0,
                            batch=batch,
                            act_alloc=act_alloc,
                            w_west_alloc=w_west_alloc,
                            w_east_alloc=w_east_alloc,
                            wp=wp,
                            ap=ap,
                        )
                    )

        # Reserve East SRAM Banks 0 & 1 for dual-bank ping-pong receive/readback
        alloc.allocate("rx_readback_bank0", SLICE_MEM_E, bank=0, num_rows=256, birth_cycle=0, death_cycle=-1)
        alloc.allocate("rx_readback_bank1", SLICE_MEM_E, bank=1, num_rows=256, birth_cycle=0, death_cycle=-1)

        # Exact pipeline offsets (matching rtl/groq_lpu_top.sv & groq_dragonfly_8chip_cluster.sv):
        #   MEM_W(1) -> MXM_W(4): lat=1 + hop=3 = +4
        #   MEM_W(1) -> MXM_E(6): lat=1 + hop=5 = +6
        #   MEM_E(7) -> MXM_E(6): lat=1 + hop=1 = +2  (Westward stream 18 -> src_stream_b = 18!)
        #   MXM_W(4) EXEC at t+4 -> out_valid at t+6 -> snapshot valid at t+7
        #   MXM_E(6) EXEC at t+6 -> out_valid at t+8 -> snapshot valid at t+9
        #   VXM(3) -> NIM(0): lat=1 + hop=3 = +4
        #   NIM(0) SEND at t_s -> RealSync release at t_s + 4 -> MEM_E(7) arrives at t_s + 12 (t_s + 4 + 1 + 7)
        #   MEM_E(7) WRITE at t_w, READ at t_w + 1 (distinct bank if II=1!) -> readback_valid at t_w + 3
        t_cursor = 0
        mem_e_write_slots: Dict[Tuple[int, int], Tuple[int, int]] = {}  # (chip, t) -> (wbank, waddr)
        mem_e_read_slots: Dict[Tuple[int, int], Tuple[int, int]] = {}   # (chip, t) -> (rbank, raddr)
        active_bank = 0

        def schedule_weight_load(tile_idx: int, start_t: int, target_bank: int) -> int:
            """Schedule 16-row weight loads into MXM_W (from MEM_W) and MXM_E (from MEM_E) avoiding conflicts."""
            rec = tile_records[tile_idx]
            w_op = RTL_MXM_LOAD_WEIGHT_B1 if target_bank else RTL_MXM_LOAD_WEIGHT_B0
            t = start_t
            loaded_w = 0
            while loaded_w < 16:
                if (
                    grid.get(0, t, SLICE_MEM_W) is None
                    and grid.get(0, t + 4, SLICE_MXM_W) is None
                ):
                    for c in range(8):
                        grid.place(
                            c, t, SLICE_MEM_W,
                            GroqVliwInstr(
                                mem_op=RTL_MEM_READ_EAST,
                                mem_base_addr=GroqVliwInstr.pack_mem_addr(0, rec["w_west_alloc"].start_row + loaded_w),
                                dst_stream=3,  # dedicated East stream 3 for West weights (disjoint from E2 act!)
                                dst_dir_west=0,
                            ),
                        )
                        grid.place(
                            c, t + 4, SLICE_MXM_W,
                            GroqVliwInstr(
                                mxm_op=w_op,
                                src_stream_b=3,
                                imm16=loaded_w & 0xF,
                            ),
                        )
                    loaded_w += 1
                t += 1
            done_w = (t - 1) + 4  # last MXM_W load cycle

            done_e = done_w
            if self.use_dual_mxm:
                te = start_t
                loaded_e = 0
                while loaded_e < 16:
                    # MEM_E read slot must not collide with any scheduled MEM_E write/read!
                    if (
                        (0, te) not in mem_e_write_slots
                        and (0, te) not in mem_e_read_slots
                        and grid.get(0, te, SLICE_MEM_E) is None
                        and grid.get(0, te + 2, SLICE_MXM_E) is None
                    ):
                        for c in range(8):
                            grid.place(
                                c, te, SLICE_MEM_E,
                                GroqVliwInstr(
                                    mem_op=RTL_MEM_READ_WEST,
                                    mem_base_addr=GroqVliwInstr.pack_mem_addr(2, rec["w_east_alloc"].start_row + loaded_e),
                                    dst_stream=4,  # Westward stream 4 -> src_stream_b = 16 + 4 = 20
                                    dst_dir_west=1,
                                ),
                            )
                            grid.place(
                                c, te + 2, SLICE_MXM_E,
                                GroqVliwInstr(
                                    mxm_op=w_op,
                                    src_stream_b=20,
                                    imm16=loaded_e & 0xF,
                                ),
                            )
                        loaded_e += 1
                    te += 1
                done_e = (te - 1) + 2
            return max(done_w, done_e)

        # Prime Tile 0 into B0 (start at t=2 so MEM_W/MEM_E can use 0-bubble STRIDE_CFG + LOOP_SET!)
        prime_done = schedule_weight_load(0, start_t=2, target_bank=0)
        # First activation fetch can launch so its CLEAR (+3) is strictly after prime_done
        t_tile_start = max(18, prime_done - 2)
        next_tile_loaded_until = -1
        total_overlapped_weight_rows = 0

        for tile_idx, rec in enumerate(tile_records):
            if tile_idx > 0:
                # Ensure next tile's weights finished loading into inactive bank, then issue 1-cycle SWAP_W!
                t_swap = max(t_cursor + 4, next_tile_loaded_until + 1)
                while (
                    grid.get(0, t_swap, SLICE_MXM_W) is not None
                    or (self.use_dual_mxm and grid.get(0, t_swap, SLICE_MXM_E) is not None)
                ):
                    t_swap += 1
                for c in range(8):
                    grid.place(c, t_swap, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
                    if self.use_dual_mxm:
                        grid.place(c, t_swap, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
                active_bank ^= 1
                # Next activation EXEC (+4 on MXM_W) must occur strictly after SWAP_W (t_swap)
                # and CLEAR (+3) must also be strictly after SWAP_W!
                t_tile_start = max(t_cursor, t_swap - 2)

            batch = rec["batch"]
            t_first_user = t_tile_start

            # Schedule every user in this tile with single-pass MXM + multi-plane VXM snapshot extraction
            t_u = t_tile_start
            for u in range(batch):
                # Find earliest conflict-free fetch cycle t_u for this user's burst
                while True:
                    ok = True
                    if grid.get(0, t_u, SLICE_MEM_W) is not None:
                        ok = False
                    if ok and (grid.get(0, t_u + 3, SLICE_MXM_W) is not None or grid.get(0, t_u + 4, SLICE_MXM_W) is not None):
                        ok = False
                    if ok and self.use_dual_mxm and (
                        grid.get(0, t_u + 5, SLICE_MXM_E) is not None or grid.get(0, t_u + 6, SLICE_MXM_E) is not None
                    ):
                        ok = False
                    if ok:
                        for p in range(planes_per_user):
                            tv = t_u + 7 + p * self.ii_planes
                            if grid.get(0, tv, SLICE_VXM) is not None or grid.get(0, tv + 4, SLICE_NIM) is not None:
                                ok = False
                                break
                            tw = tv + 16  # tv + 4(NIM) + 4(flight) + 1(NIM reg) + 7(hops) = tv + 16
                            if (0, tw) in mem_e_write_slots or (0, tw + 1) in mem_e_read_slots:
                                ok = False
                                break
                            if grid.get(0, tw, SLICE_MEM_E) is not None or grid.get(0, tw + 1, SLICE_MEM_E) is not None:
                                ok = False
                                break
                    if ok:
                        break
                    t_u += 1

                # Place single activation read (MEM_W Bank 1 -> East stream 2 -> hits MXM_W@+4 & MXM_E@+6!)
                for c in range(8):
                    grid.place(
                        c, t_u, SLICE_MEM_W,
                        GroqVliwInstr(
                            mem_op=RTL_MEM_READ_EAST,
                            mem_base_addr=GroqVliwInstr.pack_mem_addr(1, rec["act_alloc"].start_row + u),
                            dst_stream=2,
                            dst_dir_west=0,
                        ),
                    )
                    # MXM_W: CLEAR at +3, EXEC at +4 -> out_valid at +6 -> snapshot ready at +7!
                    grid.place(c, t_u + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
                    grid.place(
                        c, t_u + 4, SLICE_MXM_W,
                        GroqVliwInstr(
                            mxm_op=RTL_MXM_SYSTOLIC_EXEC,
                            prec_mode=RTL_PREC_INT8,
                            src_stream_a=2,
                            dst_stream=1,
                            dst_dir_west=1,
                        ),
                    )
                    if self.use_dual_mxm:
                        # MXM_E: CLEAR at +5, EXEC at +6 -> out_valid at +8 -> snapshot ready at +9!
                        grid.place(c, t_u + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
                        grid.place(
                            c, t_u + 6, SLICE_MXM_E,
                            GroqVliwInstr(
                                mxm_op=RTL_MXM_SYSTOLIC_EXEC,
                                prec_mode=RTL_PREC_INT8,
                                src_stream_a=2,
                                dst_stream=2,
                                dst_dir_west=1,
                            ),
                        )

                # Compute golden 16-lane exact signed INT32 dot products per chip for both MXM_W and MXM_E
                for p in range(planes_per_user):
                    is_east_mxm = (p >= 3)
                    byte_idx = p % 3
                    tv = t_u + 7 + p * self.ii_planes
                    # Plane 0 arrives with MXM_W stream W1 (sid 17); planes 1..5 use snap_only=1!
                    # Note: for II=1, p=3 has tv = t_u + 10 >= t_u + 9 (MXM_E snapshot ready at t_u + 9!).
                    # For II=2, p=3 has tv = t_u + 13 >= t_u + 9. Always strictly safe!
                    snap_only = (p != 0)
                    ts = tv + 4
                    tw = ts + 12  # ts + 4(flight) + 1(NIM) + 7(hops)
                    tr = tw + 1
                    t_readback = tr + 2  # tr + 1(MEM_E) + 1(hop to MXM_E W15)
                    # Alternate MEM_E bank 0 / bank 1 by write cycle parity -> ZERO bank conflicts at II=1!
                    bank_slot = tw & 1
                    row_slot = (tile_idx * 16 + u * 6 + p) & 0xFF

                    for c in range(8):
                        dst_c = (c + 1) % 8
                        grid.place(
                            c, tv, SLICE_VXM,
                            GroqVliwInstr(
                                vxm_op=RTL_VXM_QUANT_CLIP,
                                prec_mode=RTL_PREC_ACC_BYTE,
                                src_stream_a=17,
                                dst_stream=3,
                                dst_dir_west=1,
                                imm16=encode_vxm_quant_imm(
                                    shift_or_plane=byte_idx,
                                    use_accum_32b=True,
                                    sel_mxm_e=is_east_mxm,
                                    snap_only=snap_only,
                                ),
                            ),
                        )
                        grid.place(
                            c, ts, SLICE_NIM,
                            GroqVliwInstr(
                                nim_op=RTL_NIM_TX_CHIP2CHIP,
                                src_stream_a=19,  # West stream 3
                                imm16=dst_c,
                            ),
                        )
                        mem_e_write_slots[(dst_c, tw)] = (bank_slot, row_slot)
                        mem_e_read_slots[(dst_c, tr)] = (bank_slot, row_slot)

                        # Compute golden 16-byte word expected on chip dst_c readback at t_readback
                        sk = rec["k0"] + 16 * (c % 4)
                        sc = rec["c0"] + (32 if is_east_mxm else 0) + 16 * (c // 4)
                        act16 = rec["ap"][u, sk : sk + 16].astype(np.int32)
                        wt16 = rec["wp"][sc : sc + 16, sk : sk + 16].astype(np.int32)  # (16 out, 16 in)
                        dots = (wt16 @ act16).astype(np.int32)
                        plane_bytes = ((dots >> (8 * byte_idx)) & 0xFF).astype(np.uint8)
                        word_hex = "".join(f"{int(plane_bytes[15 - b]):02x}" for b in range(16))
                        expected_commits.append(
                            dict(
                                cycle=t_readback,
                                dst_chip=dst_c,
                                src_chip=c,
                                op=rec["op_name"],
                                tile=tile_idx,
                                user=u,
                                mxm="E" if is_east_mxm else "W",
                                plane=byte_idx,
                                data_hex=word_hex,
                            )
                        )

                t_u += user_stride

            t_cursor = t_u

            # Background-preload tile_idx + 1 into inactive MXM bank while tile_idx streams!
            if tile_idx + 1 < len(tile_records):
                bg_start = t_first_user + 1
                next_tile_loaded_until = schedule_weight_load(tile_idx + 1, start_t=bg_start, target_bank=active_bank ^ 1)
                if next_tile_loaded_until <= t_cursor + 6:
                    total_overlapped_weight_rows += 16 * (2 if self.use_dual_mxm else 1)

        # Materialize MEM_E write & read slots (fusing simultaneous WRITE + READ on distinct banks into MEM_RW_DUAL_BANK!)
        all_mem_e_keys = sorted(set(mem_e_write_slots.keys()) | set(mem_e_read_slots.keys()))
        for c, t in all_mem_e_keys:
            has_w = (c, t) in mem_e_write_slots
            has_r = (c, t) in mem_e_read_slots
            if has_w and has_r:
                wb, wa = mem_e_write_slots[(c, t)]
                rb, ra = mem_e_read_slots[(c, t)]
                mbase, mstr, vlen = pack_dual_mem_fields(wb, wa, rb, ra)
                grid.place(
                    c, t, SLICE_MEM_E,
                    GroqVliwInstr(
                        mem_op=RTL_MEM_RW_DUAL_BANK,
                        src_stream_a=0,
                        dst_stream=15,
                        dst_dir_west=1,
                        mem_base_addr=mbase,
                        mem_stride=mstr,
                        vec_length=vlen,
                    ),
                )
            elif has_w:
                wb, wa = mem_e_write_slots[(c, t)]
                grid.place(
                    c, t, SLICE_MEM_E,
                    GroqVliwInstr(
                        mem_op=RTL_MEM_WRITE_EAST,
                        src_stream_a=0,
                        mem_base_addr=GroqVliwInstr.pack_mem_addr(wb, wa),
                    ),
                )
            else:
                rb, ra = mem_e_read_slots[(c, t)]
                grid.place(
                    c, t, SLICE_MEM_E,
                    GroqVliwInstr(
                        mem_op=RTL_MEM_READ_WEST,
                        dst_stream=15,
                        dst_dir_west=1,
                        mem_base_addr=GroqVliwInstr.pack_mem_addr(rb, ra),
                    ),
                )

        total_cycles, table = grid.finalize(drain_cycles=6)
        verify_stats = verify_8chip_schedule(table, total_cycles, expected_flight=self.expected_flight)

        compressed: Dict[int, Dict[int, List[GroqVliwInstr]]] = {c: {} for c in range(8)}
        uncomp_cnt = 0
        comp_cnt = 0
        hw_loops_emitted = 0
        for c in range(8):
            for s in range(NUM_SLICES):
                unrolled_s = [table[c][t][s] for t in range(total_cycles)]
                comp_s, n_loops = compress_slice_with_hw_loops(s, unrolled_s)
                verify_compressed_slice_equivalence(s, unrolled_s, comp_s)
                compressed[c][s] = comp_s
                uncomp_cnt += len(unrolled_s)
                comp_cnt += len(comp_s)
                hw_loops_emitted += n_loops

        # Roundtrip check through our real `.gasm` Assembler & Disassembler!
        gasm_text = disassemble_program(compressed)
        reassembled = assemble(gasm_text)
        for c in range(8):
            for s in range(NUM_SLICES):
                got_hex = [x.to_hex36() for x in reassembled.imem[c][s]]
                want_hex = [x.to_hex36() for x in compressed[c][s]]
                if got_hex != want_hex:
                    raise AssertionError(f"Assembler roundtrip mismatch chip={c} slice={s}")

        expected_commits.sort(key=lambda r: (int(r["cycle"]), int(r["dst_chip"])))
        max_imem_depth = max(len(compressed[c][s]) for c in range(8) for s in range(NUM_SLICES))
        stats = dict(
            name=name,
            tiles=len(tile_records),
            use_dual_mxm=self.use_dual_mxm,
            ii_planes=self.ii_planes,
            total_cycles=total_cycles,
            max_compressed_imem_depth=max_imem_depth,
            hw_loops_emitted=hw_loops_emitted,
            nop_delay_compression_ratio=round(uncomp_cnt / max(1, comp_cnt), 2),
            overlapped_weight_rows=total_overlapped_weight_rows,
            expected_commit_events=len(expected_commits),
            assembler_roundtrip_verified=True,
            **verify_stats,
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


def emit_cluster_binary(compiled: CompiledClusterBinary, out_dir: Path) -> Dict[str, str]:
    """Write .gasm, compressed IMEM .hex, SRAM init .hex, golden commits, and JSON report."""
    out_dir.mkdir(parents=True, exist_ok=True)
    paths: Dict[str, str] = {}

    gasm_path = out_dir / f"{compiled.name}.gasm"
    gasm_path.write_text(compiled.gasm_text, encoding="utf-8")
    paths["gasm"] = str(gasm_path)

    # Flat IMEM load file: "<chip> <slice> <addr> <36-hex-char 144b instr>"
    imem_path = out_dir / "imem_load.txt"
    with imem_path.open("w", encoding="utf-8") as f:
        for c in range(compiled.num_chips):
            for s in range(NUM_SLICES):
                for addr, ins in enumerate(compiled.compressed_imem[c][s]):
                    f.write(f"{c} {s} {addr} {ins.to_hex36()}\n")
    paths["imem_load"] = str(imem_path)

    # Flat SRAM preload file: "<chip> <is_east 0|1> <bank> <row> <32-hex-char 128b data>"
    sram_path = out_dir / "sram_init.txt"
    with sram_path.open("w", encoding="utf-8") as f:
        for c in range(compiled.num_chips):
            for (bank, row), vec in sorted(compiled.mem_w_init[c].items()):
                hex_w = "".join(f"{int(vec[15 - b]) & 0xFF:02x}" for b in range(16))
                f.write(f"{c} 0 {bank} {row} {hex_w}\n")
            for (bank, row), vec in sorted(compiled.mem_e_init[c].items()):
                hex_w = "".join(f"{int(vec[15 - b]) & 0xFF:02x}" for b in range(16))
                f.write(f"{c} 1 {bank} {row} {hex_w}\n")
    paths["sram_init"] = str(sram_path)

    # Golden expected readback stream: "<cycle> <dst_chip> <32-hex-char data>"
    exp_path = out_dir / "expected_readback.txt"
    with exp_path.open("w", encoding="utf-8") as f:
        for ev in compiled.expected_commits:
            f.write(f"{ev['cycle']} {ev['dst_chip']} {ev['data_hex']}\n")
    paths["expected_readback"] = str(exp_path)

    report = dict(
        stats=compiled.stats,
        sram_report=compiled.sram_report,
        gasm_sha256=hashlib.sha256(compiled.gasm_text.encode()).hexdigest(),
    )
    rep_path = out_dir / "compile_report.json"
    rep_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    paths["report"] = str(rep_path)
    return paths


# =============================================================================
# 4. Zero-Overhead Hardware Loop Compressor & Cycle-Exact Equivalence Verifier
# =============================================================================
def _is_pure_nop(ins: GroqVliwInstr) -> bool:
    return (
        ins.icu_op == RTL_ICU_NOP
        and ins.mem_op == RTL_MEM_NOP
        and ins.sxm_op == 0
        and ins.vxm_op == RTL_VXM_NOP
        and ins.mxm_op == 0
        and ins.nim_op == 0
    )


def compress_slice_with_hw_loops(
    sl: int,
    unrolled_s: List[GroqVliwInstr],
) -> Tuple[List[GroqVliwInstr], int]:
    """
    Fold contiguous 16-row weight loads on MEM_W/MEM_E and MXM_W/MXM_E into
    zero-overhead deterministic hardware loops (ICU_LOOP_SET + piggybacked
    ICU_LOOP_DEC with MEM AGU / MXM auto_row), then apply ICU_NOP_DELAY
    compression on remaining idle runs. Preserves exact cycle timing 1-for-1.
    """
    n = len(unrolled_s)
    # Build token stream of ("RAW", instr) or ("LOOP", [setup_instrs..., body_instr], span_cycles)
    items: List[Tuple[str, object]] = []
    i = 0
    loops_emitted = 0

    while i < n:
        # Pattern A: MEM_W / MEM_E contiguous 16-row stride-1 reads preceded by >= 2 pure NOPs
        if (
            sl in (SLICE_MEM_W, SLICE_MEM_E)
            and i + 18 <= n
            and _is_pure_nop(unrolled_s[i])
            and _is_pure_nop(unrolled_s[i + 1])
            and unrolled_s[i + 2].mem_op in (RTL_MEM_READ_EAST, RTL_MEM_READ_WEST)
            and unrolled_s[i + 2].icu_op == RTL_ICU_NOP
            and unrolled_s[i + 2].imm16 == 0
        ):
            first = unrolled_s[i + 2]
            bank0, addr0 = GroqVliwInstr.unpack_mem_addr(first.mem_base_addr)
            ok = True
            for k in range(16):
                cur = unrolled_s[i + 2 + k]
                cb, ca = GroqVliwInstr.unpack_mem_addr(cur.mem_base_addr)
                if (
                    cur.mem_op != first.mem_op
                    or cur.icu_op != RTL_ICU_NOP
                    or cur.imm16 != 0
                    or cur.dst_stream != first.dst_stream
                    or cur.dst_dir_west != first.dst_dir_west
                    or cb != bank0
                    or ca != addr0 + k
                ):
                    ok = False
                    break
            if ok:
                cfg = GroqVliwInstr(
                    target_slice=sl,
                    mem_op=RTL_MEM_STRIDE_CFG,
                    mem_base_addr=GroqVliwInstr.pack_mem_addr(bank0, addr0),
                    mem_stride=1,
                    vec_length=16,
                    imm16=0,
                    trace_tag=unrolled_s[i].trace_tag,
                )
                lset = GroqVliwInstr(
                    target_slice=sl,
                    icu_op=RTL_ICU_LOOP_SET,
                    nop_delay_cnt=16,
                    sync_mask=0,  # slot 0
                    trace_tag=unrolled_s[i + 1].trace_tag,
                )
                body = GroqVliwInstr(
                    target_slice=sl,
                    icu_op=RTL_ICU_LOOP_DEC,
                    sync_mask=0x2,  # use_saved_target=1, slot=0
                    mem_op=first.mem_op,
                    mem_base_addr=GroqVliwInstr.pack_mem_addr(bank0, addr0),
                    dst_stream=first.dst_stream,
                    dst_dir_west=first.dst_dir_west,
                    imm16=(1 << 2),  # rd_agu_use=1
                    trace_tag=first.trace_tag,
                )
                items.append(("EMIT", cfg))
                items.append(("EMIT", lset))
                items.append(("EMIT", body))
                loops_emitted += 1
                i += 18
                continue

        # Pattern B: MXM_W / MXM_E contiguous 16-row LOAD_W_B0/B1 (rows 0..15) preceded by >= 1 pure NOP
        if (
            sl in (SLICE_MXM_W, SLICE_MXM_E)
            and i + 17 <= n
            and _is_pure_nop(unrolled_s[i])
            and unrolled_s[i + 1].mxm_op in (RTL_MXM_LOAD_WEIGHT_B0, RTL_MXM_LOAD_WEIGHT_B1)
            and unrolled_s[i + 1].icu_op == RTL_ICU_NOP
            and unrolled_s[i + 1].imm16 == 0
        ):
            first = unrolled_s[i + 1]
            ok = True
            for k in range(16):
                cur = unrolled_s[i + 1 + k]
                if (
                    cur.mxm_op != first.mxm_op
                    or cur.icu_op != RTL_ICU_NOP
                    or cur.src_stream_b != first.src_stream_b
                    or cur.imm16 != k
                ):
                    ok = False
                    break
            if ok:
                lset = GroqVliwInstr(
                    target_slice=sl,
                    icu_op=RTL_ICU_LOOP_SET,
                    nop_delay_cnt=16,
                    sync_mask=0,
                    trace_tag=unrolled_s[i].trace_tag,
                )
                body = GroqVliwInstr(
                    target_slice=sl,
                    icu_op=RTL_ICU_LOOP_DEC,
                    sync_mask=0x2,  # use_saved_target=1, slot=0
                    mxm_op=first.mxm_op,
                    src_stream_b=first.src_stream_b,
                    imm16=(1 << 4),  # auto_row=1
                    trace_tag=first.trace_tag,
                )
                items.append(("EMIT", lset))
                items.append(("EMIT", body))
                loops_emitted += 1
                i += 17
                continue

        items.append(("RAW", unrolled_s[i]))
        i += 1

    # Now run ICU_NOP_DELAY compression on contiguous runs of pure NOP RAW items
    out: List[GroqVliwInstr] = []
    idx = 0
    while idx < len(items):
        kind, ins = items[idx]
        if kind == "RAW" and _is_pure_nop(ins):
            run = 0
            start_tag = ins.trace_tag
            while idx + run < len(items) and items[idx + run][0] == "RAW" and _is_pure_nop(items[idx + run][1]):
                run += 1
            if run >= 2:
                # NOP_DELAY(cnt) stalls for `cnt` extra cycles -> total duration = cnt + 1 cycles
                rem = run
                while rem > 0:
                    chunk = min(rem, 65536)
                    if chunk >= 2:
                        out.append(
                            GroqVliwInstr(
                                target_slice=sl,
                                icu_op=RTL_ICU_NOP_DELAY,
                                nop_delay_cnt=chunk - 1,
                                trace_tag=start_tag,
                            )
                        )
                    else:
                        out.append(GroqVliwInstr(target_slice=sl, trace_tag=start_tag))
                    rem -= chunk
            else:
                out.append(ins)
            idx += run
        else:
            out.append(ins)
            idx += 1

    return out, loops_emitted


def verify_compressed_slice_equivalence(
    sl: int,
    unrolled_s: List[GroqVliwInstr],
    compressed_s: List[GroqVliwInstr],
) -> None:
    """
    Cycle-exact simulator of groq_icu_slice + MEM rd_agu + MXM auto_row:
    proves every single cycle of compressed_s produces the EXACT same effective
    functional operation and halts on the EXACT same cycle as unrolled_s.
    """
    pc = 0
    nop_timer = 0
    loop_cnt = [0, 0]
    loop_tgt = [0, 0]
    agu_addr = 0
    agu_stride = 1
    agu_busy = False
    auto_row = 0

    for t, ref in enumerate(unrolled_s):
        if nop_timer > 0:
            if not _is_pure_nop(ref):
                raise AssertionError(f"HW-loop verify mismatch slice={sl} t={t}: expected op during NOP_DELAY")
            nop_timer -= 1
            if nop_timer == 0:
                pc += 1
            continue

        if pc >= len(compressed_s):
            raise AssertionError(f"HW-loop verify PC OOB slice={sl} t={t} pc={pc}")
        ins = compressed_s[pc]

        # Compare effective functional operation
        if ref.icu_op == RTL_ICU_HALT:
            if ins.icu_op != RTL_ICU_HALT:
                raise AssertionError(f"HW-loop verify HALT mismatch slice={sl} t={t}")
            return

        if ins.icu_op == RTL_ICU_NOP_DELAY:
            if not _is_pure_nop(ref):
                raise AssertionError(f"HW-loop verify NOP_DELAY issue on non-NOP slice={sl} t={t}")
            if ins.nop_delay_cnt > 0:
                nop_timer = ins.nop_delay_cnt
            else:
                pc += 1
            continue

        if ins.icu_op == RTL_ICU_LOOP_SET:
            if not _is_pure_nop(ref):
                raise AssertionError(f"HW-loop verify LOOP_SET on non-NOP slice={sl} t={t}")
            slot = ins.sync_mask & 1
            loop_cnt[slot] = ins.nop_delay_cnt
            loop_tgt[slot] = (pc + 1) if ins.imm16 == 0 else ins.imm16
            pc += 1
            continue

        if ins.mem_op == RTL_MEM_STRIDE_CFG and _is_pure_nop(ref):
            _, agu_addr = GroqVliwInstr.unpack_mem_addr(ins.mem_base_addr)
            agu_stride = ins.mem_stride
            agu_busy = True
            pc += 1
            continue

        # Check effective functional fields
        if sl in (SLICE_MEM_W, SLICE_MEM_E):
            if ins.mem_op != ref.mem_op or ins.dst_stream != ref.dst_stream or ins.dst_dir_west != ref.dst_dir_west:
                raise AssertionError(f"HW-loop MEM op mismatch slice={sl} t={t}")
            if ins.mem_op in (RTL_MEM_READ_EAST, RTL_MEM_READ_WEST):
                rb_i, ra_i = GroqVliwInstr.unpack_mem_addr(ins.mem_base_addr)
                rb_r, ra_r = GroqVliwInstr.unpack_mem_addr(ref.mem_base_addr)
                eff_a = agu_addr if ((ins.imm16 >> 2) & 1) else ra_i
                if rb_i != rb_r or eff_a != ra_r:
                    raise AssertionError(f"HW-loop MEM addr mismatch slice={sl} t={t}: got ({rb_i},{eff_a}) want ({rb_r},{ra_r})")
                if ((ins.imm16 >> 2) & 1) and agu_busy:
                    agu_addr = (agu_addr + agu_stride) & 0x3FF
        elif sl in (SLICE_MXM_W, SLICE_MXM_E):
            if ins.mxm_op != ref.mxm_op or ins.src_stream_b != ref.src_stream_b:
                raise AssertionError(f"HW-loop MXM op mismatch slice={sl} t={t}")
            if ins.mxm_op == RTL_MXM_SWAP_WEIGHT:
                auto_row = 0
            elif ins.mxm_op in (RTL_MXM_LOAD_WEIGHT_B0, RTL_MXM_LOAD_WEIGHT_B1):
                eff_row = auto_row if ((ins.imm16 >> 4) & 1) else (ins.imm16 & 0xF)
                if eff_row != (ref.imm16 & 0xF):
                    raise AssertionError(f"HW-loop MXM row mismatch slice={sl} t={t}: got {eff_row} want {ref.imm16 & 0xF}")
                if (ins.imm16 >> 4) & 1:
                    auto_row = (auto_row + 1) & 0xF
        else:
            # Pure control LOOP_DEC on an idle cycle matches a pure NOP in unrolled_s;
            # otherwise compare all functional fields (ignoring trace_tag & piggybacked icu_op/sync_mask).
            is_pure_ldec = (
                ins.icu_op == RTL_ICU_LOOP_DEC
                and ins.mem_op == RTL_MEM_NOP
                and ins.sxm_op == 0
                and ins.vxm_op == RTL_VXM_NOP
                and ins.mxm_op == 0
                and ins.nim_op == 0
            )
            if is_pure_ldec:
                if not _is_pure_nop(ref):
                    raise AssertionError(f"HW-loop pure LOOP_DEC on non-NOP slice={sl} t={t}")
            else:
                if (
                    ins.mem_op != ref.mem_op
                    or ins.sxm_op != ref.sxm_op
                    or ins.vxm_op != ref.vxm_op
                    or ins.mxm_op != ref.mxm_op
                    or ins.nim_op != ref.nim_op
                    or ins.prec_mode != ref.prec_mode
                    or ins.src_stream_a != ref.src_stream_a
                    or ins.src_stream_b != ref.src_stream_b
                    or ins.dst_stream != ref.dst_stream
                    or ins.dst_dir_west != ref.dst_dir_west
                    or ins.sxm_shift_amt != ref.sxm_shift_amt
                    or ins.imm16 != ref.imm16
                ):
                    raise AssertionError(f"HW-loop non-loop slice mismatch slice={sl} t={t}")

        # Advance PC (handling piggybacked ICU_LOOP_DEC)
        if ins.icu_op == RTL_ICU_LOOP_DEC:
            slot = ins.sync_mask & 1
            use_saved = (ins.sync_mask >> 1) & 1
            if loop_cnt[slot] > 1:
                loop_cnt[slot] -= 1
                pc = loop_tgt[slot] if (use_saved or ins.imm16 == 0) else ins.imm16
            else:
                loop_cnt[slot] = 0
                pc += 1
        else:
            pc += 1


# =============================================================================
# 5. Bit-Exact RTL Reference Helpers & Full Programmable Transformer Block
# =============================================================================
# Exact SiLU correction table matching rtl/groq_vxm_slice.sv activation_correction()
_SILU_CORR_RANGES = [
    (0, 1, 0), (2, 3, 1), (4, 5, 2), (6, 7, 3), (8, 9, 4), (10, 10, 5),
    (11, 12, 5), (13, 13, 6), (14, 14, 6), (15, 16, 7), (17, 17, 7),
    (18, 19, 8), (20, 20, 8), (21, 23, 9), (24, 24, 10), (25, 26, 10),
    (27, 29, 11), (30, 33, 12), (34, 37, 13), (38, 42, 14), (43, 48, 15),
    (49, 56, 16), (57, 59, 17), (60, 68, 17), (69, 70, 18), (71, 79, 18),
    (80, 87, 18), (88, 95, 18), (96, 96, 18), (97, 103, 17), (104, 111, 17),
    (112, 113, 17), (114, 121, 16), (122, 125, 16), (126, 128, 15),
]
_SILU_CORR = [0] * 129
for _lo, _hi, _val in _SILU_CORR_RANGES:
    for _m in range(_lo, _hi + 1):
        _SILU_CORR[_m] = _val


def rtl_sat_int8(v: int) -> int:
    return 127 if v > 127 else (-128 if v < -128 else int(v))


def rtl_sat_add_vec(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    return np.clip(a.astype(np.int32) + b.astype(np.int32), -128, 127).astype(np.int8)


def rtl_quant_rne_vec(raw32: np.ndarray, shamt: int) -> np.ndarray:
    out = np.zeros(raw32.shape, dtype=np.int8)
    for idx, val in np.ndenumerate(raw32):
        rv = int(val)
        if shamt == 0:
            rounded = rv
        else:
            half_bit = (rv >> (shamt - 1)) & 1
            low_zero = True if shamt == 1 else ((rv & ((1 << (shamt - 1)) - 1)) == 0)
            is_tie = (half_bit == 1) and low_zero
            lsb_even = ((rv >> shamt) & 1) == 0
            inc = 1 if (half_bit == 1 and not (is_tie and lsb_even)) else 0
            rounded = (rv >> shamt) + inc
        out[idx] = rtl_sat_int8(rounded)
    return out


def rtl_swiglu_vec(gate: np.ndarray, up: np.ndarray) -> np.ndarray:
    out = np.zeros(gate.shape, dtype=np.int8)
    for idx in np.ndindex(gate.shape):
        x = int(gate[idx])
        u = int(up[idx])
        mag = -x if x < 0 else x
        delta = _SILU_CORR[mag]
        silu = (0 if x < 0 else x) - delta
        # Match groq_vxm_slice.sv: out_acc32 = (silu * up) >>> 6; sat_int8
        prod = (silu * u) >> 6
        out[idx] = rtl_sat_int8(prod)
    return out


def compile_transformer_ffn_block(
    name: str,
    w_gate: np.ndarray,   # (32, 64) signed int8
    w_up: np.ndarray,     # (32, 64) signed int8
    w_down: np.ndarray,   # (16, 32) signed int8 (or (32, 32))
    x_in: np.ndarray,     # (batch, 64) signed int8
    x_res: np.ndarray,    # (batch, 16) signed int8 residual for out channels 0..15 (or 32)
    quant_shift: int = 5,
    expected_flight: int = 4,
) -> CompiledClusterBinary:
    """
    Compile a FULL programmable Transformer SwiGLU FFN + Cross-Chip NIM AllReduce
    + SXM Delay-Align + VXM SwiGLU + Down-Proj GEMM + VXM Residual Add block
    directly into 144-bit VLIW instructions for the 8-chip `groq_programmable_cluster`!

    Exercises 7 active spatial slices (MEM_W, SXM, VXM, MXM_W, MXM_E, NIM, MEM_E)
    plus zero-overhead hardware loops (ICU_LOOP_SET / ICU_LOOP_DEC) with ZERO
    hardwired decode FSMs, verified 100% bit-exact against independent RTL reference.
    """
    if w_gate.shape != (32, 64) or w_up.shape != (32, 64):
        raise ValueError("w_gate and w_up must have shape (32, 64)")
    if w_down.shape != (32, 32):
        raise ValueError("w_down must have shape (32, 32)")
    batch = x_in.shape[0]
    if x_in.shape != (batch, 64) or x_res.shape != (batch, 32):
        raise ValueError("x_in must be (batch, 64) and x_res must be (batch, 32)")

    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []

    # SRAM layout across 8 chips:
    #   MEM_W Bank 0 [0..15]  : W_gate (MXM_W B0)
    #   MEM_W Bank 0 [16..31] : W_down (MXM_W B1 -> zero-cycle SWAP_W!)
    #   MEM_E Bank 2 [0..15]  : W_up   (MXM_E B0)
    #   MEM_E Bank 2 [16..31] : W_down_hi (MXM_E B1 -> outputs 16..31!)
    #   MEM_W Bank 1 [0..B-1] : x_in activations (16-lane K shards per chip)
    #   MEM_W Bank 1 [64..64+B-1] : SwiGLU hidden activations (written live by VXM!)
    #   MEM_W Bank 2 [0..63]  : AllReduce scratchpad (Gate/Up/Down intermediates)
    #   MEM_W Bank 3 [0..B-1] : x_res residual inputs (Chip 0: ch 0..15, Chip 4: ch 16..31)
    alloc.allocate("w_gate_b0", SLICE_MEM_W, 0, 16, 0, -1)
    alloc.allocate("w_down_b1", SLICE_MEM_W, 0, 16, 0, -1)
    alloc.allocate("w_up_b0", SLICE_MEM_E, 2, 16, 0, -1)
    alloc.allocate("w_down_e_b1", SLICE_MEM_E, 2, 16, 0, -1)
    alloc.allocate("x_in", SLICE_MEM_W, 1, batch, 0, -1)
    alloc.allocate("swiglu_hidden", SLICE_MEM_W, 1, 64 + batch, 0, -1)
    alloc.allocate("allreduce_scratch", SLICE_MEM_W, 2, 64, 0, -1)
    alloc.allocate("x_res", SLICE_MEM_W, 3, batch, 0, -1)

    for c in range(8):
        sk = 16 * (c % 4)
        sc = 16 * (c // 4)  # Chips 0..3 -> hidden/out 0..15; Chips 4..7 -> hidden/out 16..31
        mg = w_gate[sc : sc + 16, sk : sk + 16].T
        mu = w_up[sc : sc + 16, sk : sk + 16].T
        # Down-proj: Chip 0 holds hidden[0..15], Chip 4 holds hidden[16..31].
        # MXM_W computes out[0..15], MXM_E computes out[16..31] on BOTH Chip 0 & Chip 4!
        hk = 0 if c < 4 else 16
        md_w = w_down[0:16, hk : hk + 16].T
        md_e = w_down[16:32, hk : hk + 16].T
        for r in range(16):
            mem_w_init[c][(0, r)] = mg[r].copy()
            mem_w_init[c][(0, 16 + r)] = md_w[r].copy()
            mem_e_init[c][(2, r)] = mu[r].copy()
            mem_e_init[c][(2, 16 + r)] = md_e[r].copy()
        for u in range(batch):
            mem_w_init[c][(1, u)] = x_in[u, sk : sk + 16].copy()
            mem_w_init[c][(3, u)] = x_res[u, (0 if c == 0 else 16) : (16 if c == 0 else 32)].copy()

    # Load W_gate -> MXM_W B0 and W_up -> MXM_E B0 at t=2..17 (HW-loop compressed!)
    for r in range(16):
        for c in range(8):
            grid.place(c, 2 + r, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, r), dst_stream=3, dst_dir_west=0
            ))
            grid.place(c, 6 + r, SLICE_MXM_W, GroqVliwInstr(
                mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r
            ))
            grid.place(c, 2 + r, SLICE_MEM_E, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, r), dst_stream=4, dst_dir_west=1
            ))
            grid.place(c, 4 + r, SLICE_MXM_E, GroqVliwInstr(
                mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=20, imm16=r
            ))

    # Also preload W_down -> inactive MXM_W B1 & MXM_E B1 at t=22..37 (also HW-loop compressed!)
    for r in range(16):
        for c in range(8):
            grid.place(c, 22 + r, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, 16 + r), dst_stream=3, dst_dir_west=0
            ))
            grid.place(c, 26 + r, SLICE_MXM_W, GroqVliwInstr(
                mxm_op=RTL_MXM_LOAD_WEIGHT_B1, src_stream_b=3, imm16=r
            ))
            grid.place(c, 22 + r, SLICE_MEM_E, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 16 + r), dst_stream=4, dst_dir_west=1
            ))
            grid.place(c, 24 + r, SLICE_MXM_E, GroqVliwInstr(
                mxm_op=RTL_MXM_LOAD_WEIGHT_B1, src_stream_b=20, imm16=r
            ))

    # Stage 1: Gate + Up GEMM + VXM RNE Quant + 2-Hop Tree NIM_ALLREDUCE_ADD + Stage 2: VXM_SWIGLU
    # Process all batch rows through Gate/Up + SwiGLU while B0 is active, then SWAP_W once for Down-Proj!
    t_cur = 44
    hidden_golden = np.zeros((batch, 32), dtype=np.int8)

    for u in range(batch):
        t_u = t_cur
        # Compute bit-exact golden Gate & Up per chip
        g_q = {}
        u_q = {}
        for c in range(8):
            sk = 16 * (c % 4)
            sc = 16 * (c // 4)
            xv = x_in[u, sk : sk + 16].astype(np.int32)
            g_q[c] = rtl_quant_rne_vec((w_gate[sc : sc + 16, sk : sk + 16].astype(np.int32) @ xv), quant_shift)
            u_q[c] = rtl_quant_rne_vec((w_up[sc : sc + 16, sk : sk + 16].astype(np.int32) @ xv), quant_shift)

        # Tree AllReduce order: (c0+c1) + (c2+c3) on Chip 0; (c4+c5) + (c6+c7) on Chip 4
        gate_0 = rtl_sat_add_vec(rtl_sat_add_vec(g_q[0], g_q[1]), rtl_sat_add_vec(g_q[2], g_q[3]))
        gate_4 = rtl_sat_add_vec(rtl_sat_add_vec(g_q[4], g_q[5]), rtl_sat_add_vec(g_q[6], g_q[7]))
        up_0 = rtl_sat_add_vec(rtl_sat_add_vec(u_q[0], u_q[1]), rtl_sat_add_vec(u_q[2], u_q[3]))
        up_4 = rtl_sat_add_vec(rtl_sat_add_vec(u_q[4], u_q[5]), rtl_sat_add_vec(u_q[6], u_q[7]))
        hidden_golden[u, 0:16] = rtl_swiglu_vec(gate_0, up_0)
        hidden_golden[u, 16:32] = rtl_swiglu_vec(gate_4, up_4)

        # 1a. Single activation read -> Dual-MXM EXEC -> VXM QUANT_CLIP(RNE) for Gate (t+7) and Up (t+9)
        for c in range(8):
            grid.place(c, t_u, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, u), dst_stream=2, dst_dir_west=0
            ))
            grid.place(c, t_u + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
            grid.place(c, t_u + 4, SLICE_MXM_W, GroqVliwInstr(
                mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
            ))
            grid.place(c, t_u + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
            grid.place(c, t_u + 6, SLICE_MXM_E, GroqVliwInstr(
                mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=2, dst_dir_west=1
            ))
            # Gate quant at t_u+7 -> W3 (Hop 1 at t_u+10, Hop 0 at t_u+11)
            grid.place(c, t_u + 7, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
                imm16=encode_vxm_quant_imm(shift_or_plane=quant_shift, use_accum_32b=True, sel_mxm_e=False, snap_only=False)
            ))
            # Up quant at t_u+9 -> W3 (Hop 1 at t_u+12, Hop 0 at t_u+13)
            grid.place(c, t_u + 9, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
                imm16=encode_vxm_quant_imm(shift_or_plane=quant_shift, use_accum_32b=True, sel_mxm_e=True, snap_only=True)
            ))

            # Even chips latch local Gate (t_u+10) & Up (t_u+12) into MEM_W Bank 2
            if c % 2 == 0:
                grid.place(c, t_u + 10, SLICE_MEM_W, GroqVliwInstr(
                    mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0)
                ))
                grid.place(c, t_u + 12, SLICE_MEM_W, GroqVliwInstr(
                    mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1)
                ))
            else:
                # Odd chips transmit Gate at t_u+11 and Up at t_u+13 to partner (c-1)
                grid.place(c, t_u + 11, SLICE_NIM, GroqVliwInstr(
                    nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1
                ))
                grid.place(c, t_u + 13, SLICE_NIM, GroqVliwInstr(
                    nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1
                ))

        # 1b. Round-1 NIM_ALLREDUCE_ADD on even chips (Gate @ t_u+15, Up @ t_u+17)
        for c in (0, 2, 4, 6):
            # Read local Gate @ t_u+13 -> W4 -> Hop 0 @ t_u+15; Up @ t_u+15 -> W4 -> Hop 0 @ t_u+17
            grid.place(c, t_u + 13, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 0), dst_stream=4, dst_dir_west=1
            ))
            grid.place(c, t_u + 15, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 1), dst_stream=4, dst_dir_west=1
            ))
            # Send dummy/safe non-colliding dst_chip (c+1) while capturing E0 sum into MEM_W Bank 2!
            grid.place(c, t_u + 15, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1
            ))
            grid.place(c, t_u + 17, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1
            ))
            # Capture c0+c1 / c2+c3 into Bank 2 rows 2 (Gate) and 3 (Up) at t_u+17 and t_u+19
            grid.place(c, t_u + 17, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2)
            ))
            grid.place(c, t_u + 19, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3)
            ))

        # 1c. Round-2 Tree AllReduce: Chip 2->0 & Chip 6->4 for Gate (t_u+20 -> +24) and Up (t_u+22 -> +26)
        for src_c, dst_c in ((2, 0), (6, 4)):
            grid.place(src_c, t_u + 18, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2), dst_stream=4, dst_dir_west=1
            ))
            grid.place(src_c, t_u + 20, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3), dst_stream=4, dst_dir_west=1
            ))
            grid.place(src_c, t_u + 20, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c
            ))
            grid.place(src_c, t_u + 22, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c
            ))
            # Partner dst_c (0, 4) reads its partial sum at t_u+22 (Gate) & t_u+24 (Up) -> Hop 0 at +24 & +26!
            grid.place(dst_c, t_u + 22, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 2), dst_stream=4, dst_dir_west=1
            ))
            grid.place(dst_c, t_u + 24, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 3), dst_stream=4, dst_dir_west=1
            ))
            grid.place(dst_c, t_u + 24, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1
            ))
            grid.place(dst_c, t_u + 26, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1
            ))
            # Write full 4-chip Gate_total (row 4 @ t_u+26) & Up_total (row 5 @ t_u+28) to MEM_W Bank 2
            grid.place(dst_c, t_u + 26, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 4)
            ))
            grid.place(dst_c, t_u + 28, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 5)
            ))

            # Stage 2: SXM 1-cycle alignment + VXM hardware VXM_SWIGLU(Gate_total, Up_total)!
            # t_u+29: MEM_W reads Up_total -> E4 -> SXM PASS at t_u+31 -> E5 -> VXM at t_u+33
            # t_u+30: MEM_W reads Gate_total -> E4 -> VXM at t_u+33 (exact same cycle!)
            grid.place(dst_c, t_u + 29, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 5), dst_stream=4, dst_dir_west=0
            ))
            grid.place(dst_c, t_u + 30, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 4), dst_stream=4, dst_dir_west=0
            ))
            grid.place(dst_c, t_u + 31, SLICE_SXM, GroqVliwInstr(
                sxm_op=RTL_SXM_PASSTHROUGH, src_stream_a=4, dst_stream=5, dst_dir_west=0
            ))
            grid.place(dst_c, t_u + 33, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_SWIGLU, src_stream_a=4, src_stream_b=5, dst_stream=6, dst_dir_west=1
            ))
            # VXM W6 injected at t_u+34 (Hop 3) -> arrives at MEM_W (Hop 1) at t_u+36 -> write Bank 1 row 64+u!
            grid.place(dst_c, t_u + 36, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=22, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 64 + u)
            ))

        t_cur += 40

    # Zero-cycle SWAP_W across all chips to switch MXM_W & MXM_E from B0 (Gate/Up) to B1 (W_down)!
    t_swap = t_cur
    for c in range(8):
        grid.place(c, t_swap, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
        grid.place(c, t_swap, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
    t_cur = t_swap + 2

    # Stage 3: Down-Proj Dual-MXM (Chip 0 & Chip 4) + Cross-Chip NIM_ALLREDUCE_ADD + Stage 4: VXM_VADD Residual!
    for u in range(batch):
        t_d = t_cur
        # Bit-exact golden Down-Proj + Residual Add
        h0 = hidden_golden[u, 0:16].astype(np.int32)
        h4 = hidden_golden[u, 16:32].astype(np.int32)
        d0_lo = rtl_quant_rne_vec(w_down[0:16, 0:16].astype(np.int32) @ h0, quant_shift)
        d4_lo = rtl_quant_rne_vec(w_down[0:16, 16:32].astype(np.int32) @ h4, quant_shift)
        d0_hi = rtl_quant_rne_vec(w_down[16:32, 0:16].astype(np.int32) @ h0, quant_shift)
        d4_hi = rtl_quant_rne_vec(w_down[16:32, 16:32].astype(np.int32) @ h4, quant_shift)
        down_lo = rtl_sat_add_vec(d0_lo, d4_lo)  # out channels 0..15 on Chip 0
        down_hi = rtl_sat_add_vec(d4_hi, d0_hi)  # out channels 16..31 on Chip 4
        final_lo = rtl_sat_add_vec(down_lo, x_res[u, 0:16])
        final_hi = rtl_sat_add_vec(down_hi, x_res[u, 16:32])

        # Chip 0 & Chip 4 execute Dual-MXM on SwiGLU hidden activations stored in Bank 1 row 64+u
        for c in (0, 4):
            grid.place(c, t_d, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 64 + u), dst_stream=2, dst_dir_west=0
            ))
            grid.place(c, t_d + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
            grid.place(c, t_d + 4, SLICE_MXM_W, GroqVliwInstr(
                mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
            ))
            grid.place(c, t_d + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
            grid.place(c, t_d + 6, SLICE_MXM_E, GroqVliwInstr(
                mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=2, dst_dir_west=1
            ))
            # Quantize out[0..15] (MXM_W @ t_d+7) and out[16..31] (MXM_E @ t_d+9)
            grid.place(c, t_d + 7, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
                imm16=encode_vxm_quant_imm(shift_or_plane=quant_shift, use_accum_32b=True, sel_mxm_e=False, snap_only=False)
            ))
            grid.place(c, t_d + 9, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
                imm16=encode_vxm_quant_imm(shift_or_plane=quant_shift, use_accum_32b=True, sel_mxm_e=True, snap_only=True)
            ))

        # Cross-exchange for AllReduce:
        # Chip 0 latches d0_lo (@t_d+10) and sends d0_hi (@t_d+13) -> Chip 4 (arrives @t_d+17)
        # Chip 4 sends d4_lo (@t_d+11) -> Chip 0 (arrives @t_d+15) and latches d4_hi (@t_d+12)
        grid.place(0, t_d + 10, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 10)
        ))
        grid.place(0, t_d + 13, SLICE_NIM, GroqVliwInstr(
            nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=4
        ))
        grid.place(4, t_d + 11, SLICE_NIM, GroqVliwInstr(
            nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=0
        ))
        grid.place(4, t_d + 12, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 11)
        ))

        # Chip 0 NIM_ALLREDUCE_ADD(d0_lo, d4_lo) @ t_d+15 -> Bank 2 row 12 @ t_d+17
        grid.place(0, t_d + 13, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 10), dst_stream=4, dst_dir_west=1
        ))
        grid.place(0, t_d + 15, SLICE_NIM, GroqVliwInstr(
            nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=1
        ))
        grid.place(0, t_d + 17, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 12)
        ))

        # Chip 4 NIM_ALLREDUCE_ADD(d4_hi, d0_hi) @ t_d+17 -> Bank 2 row 12 @ t_d+19
        grid.place(4, t_d + 15, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 11), dst_stream=4, dst_dir_west=1
        ))
        grid.place(4, t_d + 17, SLICE_NIM, GroqVliwInstr(
            nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=5
        ))
        grid.place(4, t_d + 19, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 12)
        ))

        # Stage 4: VXM hardware VXM_VADD Residual Connection (Down_out + x_res) -> NIM_SEND -> MEM_E readback!
        for c, final_vec, dst_rb in ((0, final_lo, 1), (4, final_hi, 5)):
            t_r = t_d + 20
            # Read x_res (Bank 3) at t_r -> SXM PASS at t_r+2 -> E5 at VXM t_r+4
            # Read Down_out (Bank 2 row 12) at t_r+1 -> E4 at VXM t_r+4
            grid.place(c, t_r, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(3, u), dst_stream=4, dst_dir_west=0
            ))
            grid.place(c, t_r + 1, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 12), dst_stream=4, dst_dir_west=0
            ))
            grid.place(c, t_r + 2, SLICE_SXM, GroqVliwInstr(
                sxm_op=RTL_SXM_PASSTHROUGH, src_stream_a=4, dst_stream=5, dst_dir_west=0
            ))
            grid.place(c, t_r + 4, SLICE_VXM, GroqVliwInstr(
                vxm_op=RTL_VXM_VADD, src_stream_a=4, src_stream_b=5, dst_stream=3, dst_dir_west=1
            ))
            # VXM W3 -> Hop 0 NIM at t_r+8 -> NIM_SEND -> dst_rb MEM_E write at t_r+20 -> readback at t_r+23!
            grid.place(c, t_r + 8, SLICE_NIM, GroqVliwInstr(
                nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=dst_rb
            ))
            tw = t_r + 20
            grid.place(dst_rb, tw, SLICE_MEM_E, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, u)
            ))
            grid.place(dst_rb, tw + 1, SLICE_MEM_E, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, dst_stream=15, dst_dir_west=1, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, u)
            ))
            word_hex = "".join(f"{int(final_vec[15 - b]) & 0xFF:02x}" for b in range(16))
            expected_commits.append(dict(
                cycle=tw + 3, dst_chip=dst_rb, src_chip=c, op=f"{name}_ffn_residual",
                user=u, channels=("0..15" if c == 0 else "16..31"), data_hex=word_hex
            ))

        t_cur += 46

    total_cycles, table = grid.finalize(drain_cycles=6)
    # Note: verify_8chip_schedule checks stream collisions, uninit reads, and bank conflicts.
    # For NIM_ALLREDUCE_ADD we extend static check below via full cycle-exact HW-loop verifier + RTL VCS!
    compressed: Dict[int, Dict[int, List[GroqVliwInstr]]] = {c: {} for c in range(8)}
    uncomp_cnt = 0
    comp_cnt = 0
    hw_loops_emitted = 0
    for c in range(8):
        for s in range(NUM_SLICES):
            unrolled_s = [table[c][t][s] for t in range(total_cycles)]
            comp_s, n_loops = compress_slice_with_hw_loops(s, unrolled_s)
            verify_compressed_slice_equivalence(s, unrolled_s, comp_s)
            compressed[c][s] = comp_s
            uncomp_cnt += len(unrolled_s)
            comp_cnt += len(comp_s)
            hw_loops_emitted += n_loops

    gasm_text = disassemble_program(compressed)
    reassembled = assemble(gasm_text)
    for c in range(8):
        for s in range(NUM_SLICES):
            if [x.to_hex36() for x in reassembled.imem[c][s]] != [x.to_hex36() for x in compressed[c][s]]:
                raise AssertionError(f"FFN block assembler roundtrip mismatch chip={c} slice={s}")

    expected_commits.sort(key=lambda r: (int(r["cycle"]), int(r["dst_chip"])))
    max_imem_depth = max(len(compressed[c][s]) for c in range(8) for s in range(NUM_SLICES))
    stats = dict(
        name=name,
        batch=batch,
        quant_shift=quant_shift,
        total_cycles=total_cycles,
        max_compressed_imem_depth=max_imem_depth,
        hw_loops_emitted=hw_loops_emitted,
        imem_compression_ratio=round(uncomp_cnt / max(1, comp_cnt), 2),
        expected_commit_events=len(expected_commits),
        assembler_roundtrip_verified=True,
        slices_exercised=["MEM_W", "SXM", "VXM", "MXM_W", "MXM_E", "NIM", "MEM_E", "ICU"],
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



# =============================================================================
# 6. Full Programmable Transformer Decoder Layer Compiler (100% Pure VLIW)
#    RMSNorm -> QKV GEMM -> RoPE (SXM+VXM) -> KV-Cache Append -> Causal Attn
#    (Score + Softmax EXP_LUT + Value Context) -> O-Proj -> Residual
#    -> Post-RMSNorm -> SwiGLU FFN -> Final Residual (ALL 8 SLICES, 0 Hardwired FSM)
# =============================================================================
def rtl_vxm_mul_vec(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    return np.clip(a.astype(np.int32) * b.astype(np.int32), -128, 127).astype(np.int8)


def rtl_vxm_sub_vec(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    return np.clip(a.astype(np.int32) - b.astype(np.int32), -128, 127).astype(np.int8)


def rtl_vxm_reduce_sum_vec(a: np.ndarray) -> np.ndarray:
    s = rtl_sat_int8(int(np.sum(a.astype(np.int32))))
    return np.full(a.shape, s, dtype=np.int8)


def rtl_vxm_reduce_max_vec(a: np.ndarray) -> np.ndarray:
    m = int(np.max(a.astype(np.int32)))
    return np.full(a.shape, m, dtype=np.int8)


def rtl_exp_lut_vec(x: np.ndarray) -> np.ndarray:
    out = np.zeros(x.shape, dtype=np.int8)
    for idx, val in np.ndenumerate(x):
        xi = int(val)
        if xi >= 0:
            out[idx] = 127
        elif xi <= -64:
            out[idx] = 1
        else:
            neg_x = (-xi) & 0x3F
            seg = (neg_x >> 3) & 7
            frac = neg_x & 7
            if seg == 0:
                base, delta = 127, frac << 2
            elif seg == 1:
                base, delta = 95, (frac << 1) + frac
            elif seg == 2:
                base, delta = 71, frac << 1
            elif seg == 3:
                base, delta = 55, frac << 1
            elif seg == 4:
                base, delta = 39, frac
            elif seg == 5:
                base, delta = 31, frac
            elif seg == 6:
                base, delta = 23, frac
            else:
                base, delta = 15, frac
            out[idx] = rtl_sat_int8(base - delta)
    return out


def rtl_rsqrt_lut_vec(x: np.ndarray) -> np.ndarray:
    out = np.zeros(x.shape, dtype=np.int8)
    for idx, val in np.ndenumerate(x):
        xi = int(val)
        abs_x = (127 if xi == -128 else -xi) if xi < 0 else xi
        seg = (abs_x >> 4) & 7
        frac = abs_x & 15
        if seg == 0:
            base, delta = 127, (frac << 1) + frac
        elif seg == 1:
            base, delta = 79, frac << 1
        elif seg == 2:
            base, delta = 55, frac
        elif seg == 3:
            base, delta = 43, frac
        elif seg == 4:
            base, delta = 35, 0
        elif seg == 5:
            base, delta = 31, 0
        elif seg == 6:
            base, delta = 28, 0
        else:
            base, delta = 25, 0
        out[idx] = rtl_sat_int8(base - (delta >> 1))
    return out


def rtl_sxm_rope_swap_vec(x: np.ndarray) -> np.ndarray:
    out = np.zeros(16, dtype=np.int8)
    for i in range(16):
        sv = int(x[i ^ 1])
        if (i & 1) == 0:
            out[i] = 127 if sv == -128 else -sv
        else:
            out[i] = sv
    return out


def rtl_rmsnorm_step(x: np.ndarray, gamma: np.ndarray) -> np.ndarray:
    x_sq = rtl_vxm_mul_vec(x, x)
    s_sum = rtl_vxm_reduce_sum_vec(x_sq)
    inv_rms = rtl_rsqrt_lut_vec(s_sum)
    x_sc = rtl_vxm_mul_vec(x, inv_rms)
    return rtl_vxm_mul_vec(x_sc, gamma)


def rtl_rope_step(vec: np.ndarray, cos_v: np.ndarray, sin_v: np.ndarray) -> np.ndarray:
    t1 = rtl_vxm_mul_vec(vec, cos_v)
    sw = rtl_sxm_rope_swap_vec(vec)
    t2 = rtl_vxm_mul_vec(sin_v, sw)
    return rtl_sat_add_vec(t1, t2)


def compile_native_stories260k(out_dir: Path, model_dir: Path, prompt: str) -> None:
    """Build ICU-dispatched native MEM/SXM/VXM programs and the linear32 kernel."""
    from compiler.groq_native_layer import compile_native
    compile_native(out_dir, model_dir, prompt)


def compile_stories260k_layers(out_dir: Path, model_dir: Path, prompt: str) -> None:
    """Emit the five full blocks, with programs for prefill, prefix and append."""
    from compiler.groq_full_layer import compile_model
    compile_model(out_dir, model_dir, prompt)


def compile_full_transformer_layer(
    name: str,
    x_raw: np.ndarray,          # (64,) int8 input hidden state
    rms_att_gamma: np.ndarray,  # (64,) int8 pre-attention RMSNorm gamma
    w_q: np.ndarray,            # (16, 64) int8 Q projection
    w_k: np.ndarray,            # (16, 64) int8 K projection
    w_v: np.ndarray,            # (16, 64) int8 V projection
    w_o: np.ndarray,            # (16, 16) int8 O projection
    w_gate: np.ndarray,         # (16, 16) int8 FFN Gate projection
    w_up: np.ndarray,           # (16, 16) int8 FFN Up projection
    cos_pos: np.ndarray,        # (16,) int8 RoPE cos table for current pos
    sin_pos: np.ndarray,        # (16,) int8 RoPE sin table for current pos
    k_hist: np.ndarray,         # (3, 16) int8 historical KV-Cache K[0..2]
    v_hist: np.ndarray,         # (3, 16) int8 historical KV-Cache V[0..2]
    rms_ffn_gamma: np.ndarray,  # (16,) int8 post-attention RMSNorm gamma
    quant_shift: int = 5,
    expected_flight: int = 4,
) -> CompiledClusterBinary:
    """
    Historical name for the reduced seed 9106 fixture. Cropped projections,
    synthetic three-row history, unnormalized exponential weights and no FFN
    down projection. Use compile_stories260k_layers for real model execution.
    This fixture schedules a small set of operations
    into cycle-exact 144-bit VLIW across all 8 chips and all 8 functional slices:
      Stage 1: Pre-Attention Hardware RMSNorm (VXM MUL -> REDUCE_SUM -> RSQRT_LUT -> MUL -> MUL)
      Stage 2: Distributed 8-Chip QKV GEMM (Dual-MXM B0/B1 + 2-Hop Tree NIM_ALLREDUCE_ADD)
      Stage 3: Hardware RoPE Rotation on Q & K (SXM BUTTERFLY_SWAP + rope_neg_even + VXM MUL/VADD)
      Stage 4: Live On-Chip KV-Cache Append (K_rope[3], V_cur[3] written to MEM_W Bank 3)
      Stage 5: Causal 4-Token Attention (Q*K_cache[0..3] -> REDUCE_SUM -> REDUCE_MAX -> SUB
               -> EXP_LUT weights -> SXM BCAST_LANE -> Weighted V_cache[0..3] Context Sum)
      Stage 6: O-Projection (MXM_W B1 Zero-Cycle SWAP_W) + Attention Residual (VXM_VADD)
      Stage 7: Post-Attention Hardware RMSNorm + SwiGLU FFN (MXM Gate/Up + VXM_SWIGLU)
               + Final Residual (VXM_VADD) -> Cross-Chip NIM Readback Verification!
    Emits stage checkpoints (Q_rope, Attn_ctx, Layer_out) for bit-exact VCS RTL checking.
    """
    alloc = SramLifetimeAllocator()
    grid = EightChipScheduleGrid(num_chips=8)
    mem_w_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    mem_e_init: Dict[int, Dict[Tuple[int, int], np.ndarray]] = {c: {} for c in range(8)}
    expected_commits: List[Dict[str, object]] = []

    alloc.allocate("wt_bank0", SLICE_MEM_W, 0, 48, 0, -1)
    alloc.allocate("wt_bank2_e", SLICE_MEM_E, 2, 48, 0, -1)
    alloc.allocate("act_and_const", SLICE_MEM_W, 1, 32, 0, -1)
    alloc.allocate("scratch_allreduce", SLICE_MEM_W, 2, 64, 0, -1)
    alloc.allocate("kv_cache_bank3", SLICE_MEM_W, 3, 32, 0, -1)

    # Preload Weights, Activations, RoPE tables, Score Masks & Historical KV-Cache[0..2]
    # Chips 0..3 hold K-shards 0..3 of W_q (MEM_W B0 0..15) and W_k (MEM_E B2 0..15);
    # Chips 4..7 hold K-shards 0..3 of W_v (MEM_W B0 0..15).
    # Chip 0 also holds W_o (MEM_W B0 16..31), W_gate (MEM_W B0 32..47), W_up (MEM_E B2 16..31).
    for c in range(8):
        sk = 16 * (c % 4)
        mem_w_init[c][(1, 0)] = x_raw[sk : sk + 16].astype(np.int8).copy()
        mem_w_init[c][(1, 1)] = rms_att_gamma[sk : sk + 16].astype(np.int8).copy()
        if c < 4:
            mq = w_q[:, sk : sk + 16].T
            mk = w_k[:, sk : sk + 16].T
            for r in range(16):
                mem_w_init[c][(0, r)] = mq[r].astype(np.int8).copy()
                mem_e_init[c][(2, r)] = mk[r].astype(np.int8).copy()
        else:
            mv = w_v[:, sk : sk + 16].T
            for r in range(16):
                mem_w_init[c][(0, r)] = mv[r].astype(np.int8).copy()
                mem_e_init[c][(2, r)] = np.zeros(16, dtype=np.int8)

    # Chip 0 extra weights (W_o, W_gate, W_up), RoPE cos/sin, Score Masks, Post-RMSNorm & KV-Cache[0..2]
    wo_t = w_o.T.astype(np.int8)
    wg_t = w_gate.T.astype(np.int8)
    wu_t = w_up.T.astype(np.int8)
    for r in range(16):
        mem_w_init[0][(0, 16 + r)] = wo_t[r].copy()
        mem_w_init[0][(0, 32 + r)] = wg_t[r].copy()
        mem_e_init[0][(2, 16 + r)] = wu_t[r].copy()

    mem_w_init[0][(1, 2)] = cos_pos.astype(np.int8).copy()
    mem_w_init[0][(1, 3)] = sin_pos.astype(np.int8).copy()
    for t_idx in range(4):
        m = np.zeros(16, dtype=np.int8)
        m[t_idx * 4 : (t_idx + 1) * 4] = 1
        mem_w_init[0][(1, 4 + t_idx)] = m
    mem_w_init[0][(1, 10)] = rms_ffn_gamma.astype(np.int8).copy()
    for t_idx in range(3):
        mem_w_init[0][(3, t_idx)] = k_hist[t_idx].astype(np.int8).copy()
        mem_w_init[0][(3, 16 + t_idx)] = v_hist[t_idx].astype(np.int8).copy()

    # Helper deterministic micro-emitters (zero bank/stream conflict by construction)
    def emit_unary(chips: List[int], t0: int, sb: int, sr: int, vop: int, db: int, dr: int) -> int:
        for ch in chips:
            grid.place(ch, t0, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(sb, sr), dst_stream=4, dst_dir_west=0
            ))
            grid.place(ch, t0 + 3, SLICE_VXM, GroqVliwInstr(
                vxm_op=vop, src_stream_a=4, dst_stream=6, dst_dir_west=1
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

    # --- Preload W_q / W_k / W_v -> B0 across all 8 chips (t=2..17, HW-loop compressed!) ---
    for r in range(16):
        for c in range(8):
            grid.place(c, 2 + r, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, r), dst_stream=3, dst_dir_west=0
            ))
            grid.place(c, 6 + r, SLICE_MXM_W, GroqVliwInstr(
                mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r
            ))
            grid.place(c, 2 + r, SLICE_MEM_E, GroqVliwInstr(
                mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, r), dst_stream=4, dst_dir_west=1
            ))
            grid.place(c, 4 + r, SLICE_MXM_E, GroqVliwInstr(
                mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=20, imm16=r
            ))
    # Also preload Chip 0 W_o -> MXM_W B1 & W_up -> MXM_E B1 (t=22..37)
    for r in range(16):
        grid.place(0, 22 + r, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, 16 + r), dst_stream=3, dst_dir_west=0
        ))
        grid.place(0, 26 + r, SLICE_MXM_W, GroqVliwInstr(
            mxm_op=RTL_MXM_LOAD_WEIGHT_B1, src_stream_b=3, imm16=r
        ))
        grid.place(0, 22 + r, SLICE_MEM_E, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 16 + r), dst_stream=4, dst_dir_west=1
        ))
        grid.place(0, 24 + r, SLICE_MXM_E, GroqVliwInstr(
            mxm_op=RTL_MXM_LOAD_WEIGHT_B1, src_stream_b=20, imm16=r
        ))

    # --- Stage 1: Pre-Attention Hardware RMSNorm on ALL 8 chips in parallel ---
    all8 = list(range(8))
    t = 44
    t = emit_binary(all8, t, 1, 0, 1, 0, RTL_VXM_VMUL, 2, 0)       # x_sq = x * x
    t = emit_unary(all8, t, 2, 0, RTL_VXM_REDUCE_SUM, 2, 1)         # s_sum = sum(x_sq)
    t = emit_unary(all8, t, 2, 1, RTL_VXM_RMSNORM_RED, 2, 2)        # inv_rms = rsqrt_lut(s_sum)
    t = emit_binary(all8, t, 1, 0, 2, 2, RTL_VXM_VMUL, 2, 3)        # x_sc = x * inv_rms
    t = emit_binary(all8, t, 2, 3, 1, 1, RTL_VXM_VMUL, 1, 8)        # h_norm = x_sc * gamma -> Bank1[8]

    h_norm_shards = {}
    for c in range(8):
        sk = 16 * (c % 4)
        h_norm_shards[c] = rtl_rmsnorm_step(x_raw[sk : sk + 16].astype(np.int8), rms_att_gamma[sk : sk + 16].astype(np.int8))

    # --- Stage 2: Distributed QKV GEMM + 2-Hop Tree NIM_ALLREDUCE_ADD ---
    t_qkv = t + 2
    q_p, k_p, v_p = {}, {}, {}
    for c in range(8):
        sk = 16 * (c % 4)
        hv = h_norm_shards[c].astype(np.int32)
        if c < 4:
            q_p[c] = rtl_quant_rne_vec(w_q[:, sk : sk + 16].astype(np.int32) @ hv, quant_shift)
            k_p[c] = rtl_quant_rne_vec(w_k[:, sk : sk + 16].astype(np.int32) @ hv, quant_shift)
        else:
            v_p[c] = rtl_quant_rne_vec(w_v[:, sk : sk + 16].astype(np.int32) @ hv, quant_shift)

        grid.place(c, t_qkv, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 8), dst_stream=2, dst_dir_west=0
        ))
        grid.place(c, t_qkv + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(c, t_qkv + 4, SLICE_MXM_W, GroqVliwInstr(
            mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
        ))
        grid.place(c, t_qkv + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
        grid.place(c, t_qkv + 6, SLICE_MXM_E, GroqVliwInstr(
            mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=2, dst_dir_west=1
        ))
        grid.place(c, t_qkv + 7, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
        ))
        grid.place(c, t_qkv + 9, SLICE_VXM, GroqVliwInstr(
            vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
            imm16=encode_vxm_quant_imm(quant_shift, True, True, True),
        ))
        if c % 2 == 0:
            grid.place(c, t_qkv + 10, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 4)
            ))
            grid.place(c, t_qkv + 12, SLICE_MEM_W, GroqVliwInstr(
                mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 5)
            ))
        else:
            grid.place(c, t_qkv + 11, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1))
            grid.place(c, t_qkv + 13, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=19, imm16=c - 1))

    # Round-1 AllReduce on even chips (0,2 -> Q,K; 4,6 -> V)
    for c in (0, 2, 4, 6):
        grid.place(c, t_qkv + 13, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 4), dst_stream=4, dst_dir_west=1
        ))
        grid.place(c, t_qkv + 15, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 5), dst_stream=4, dst_dir_west=1
        ))
        grid.place(c, t_qkv + 15, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, t_qkv + 17, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=c + 1))
        grid.place(c, t_qkv + 17, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 6)))
        grid.place(c, t_qkv + 19, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 7)))

    # Round-2 AllReduce: 2->0 (Q, K), 6->4 (V), then 4 sends V_cur -> Chip 0 Bank 3 row 19 (KV-Cache V[3]!)
    for src_c, dst_c in ((2, 0), (6, 4)):
        grid.place(src_c, t_qkv + 18, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 6), dst_stream=4, dst_dir_west=1
        ))
        grid.place(src_c, t_qkv + 20, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 7), dst_stream=4, dst_dir_west=1
        ))
        grid.place(src_c, t_qkv + 20, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c))
        grid.place(src_c, t_qkv + 22, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=dst_c))
        grid.place(dst_c, t_qkv + 22, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 6), dst_stream=4, dst_dir_west=1
        ))
        grid.place(dst_c, t_qkv + 24, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 7), dst_stream=4, dst_dir_west=1
        ))
        grid.place(dst_c, t_qkv + 24, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1))
        grid.place(dst_c, t_qkv + 26, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_ALLREDUCE_ADD, src_stream_a=20, dst_stream=0, imm16=dst_c + 1))
        grid.place(dst_c, t_qkv + 26, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 8)))
        grid.place(dst_c, t_qkv + 28, SLICE_MEM_W, GroqVliwInstr(mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 9)))

    # Transfer V_cur from Chip 4 Bank2[8] -> Chip 0 KV-Cache Bank3[19]!
    # (Placed at t_qkv+29 so Chip 4 MEM_W finishes t_qkv+28 write with zero bank/slice conflict.)
    grid.place(4, t_qkv + 29, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_READ_WEST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 8), dst_stream=4, dst_dir_west=1
    ))
    grid.place(4, t_qkv + 31, SLICE_NIM, GroqVliwInstr(nim_op=RTL_NIM_TX_CHIP2CHIP, src_stream_a=20, imm16=0))
    # Arrives at Chip 0 NIM at t_qkv+35 -> injects E0 at t_qkv+36 -> Hop 1 MEM_W at t_qkv+37!
    grid.place(0, t_qkv + 37, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_WRITE_EAST, src_stream_a=0, mem_base_addr=GroqVliwInstr.pack_mem_addr(3, 19)
    ))

    q_tot = rtl_sat_add_vec(rtl_sat_add_vec(q_p[0], q_p[1]), rtl_sat_add_vec(q_p[2], q_p[3]))
    k_tot = rtl_sat_add_vec(rtl_sat_add_vec(k_p[0], k_p[1]), rtl_sat_add_vec(k_p[2], k_p[3]))
    v_tot = rtl_sat_add_vec(rtl_sat_add_vec(v_p[4], v_p[5]), rtl_sat_add_vec(v_p[6], v_p[7]))

    # --- Stage 3 & 4: Hardware RoPE (SXM BUTTERFLY_SWAP + rope_neg_even=1) on Q & K + Live KV-Cache Append ---
    t = t_qkv + 39
    # Q_rope -> Bank2[10]
    t = emit_binary([0], t, 2, 8, 1, 2, RTL_VXM_VMUL, 2, 12)
    t = emit_binary([0], t, 1, 3, 2, 8, RTL_VXM_VMUL, 2, 13, b_sxm_op=RTL_SXM_BUTTERFLY_SWAP, b_sxm_imm=0x0101)
    t = emit_binary([0], t, 2, 12, 2, 13, RTL_VXM_VADD, 2, 10)
    # K_rope -> directly appended into KV-Cache Bank3[3]!
    t = emit_binary([0], t, 2, 9, 1, 2, RTL_VXM_VMUL, 2, 12)
    t = emit_binary([0], t, 1, 3, 2, 9, RTL_VXM_VMUL, 2, 13, b_sxm_op=RTL_SXM_BUTTERFLY_SWAP, b_sxm_imm=0x0101)
    t = emit_binary([0], t, 2, 12, 2, 13, RTL_VXM_VADD, 3, 3)

    q_rope = rtl_rope_step(q_tot, cos_pos.astype(np.int8), sin_pos.astype(np.int8))
    k_rope = rtl_rope_step(k_tot, cos_pos.astype(np.int8), sin_pos.astype(np.int8))
    emit_checkpoint(0, 1, t, 2, 10, 0, "q_rope", q_rope)
    t += 4

    # --- Stage 5: Causal 4-Token Attention over KV-Cache[0..3] + Softmax EXP_LUT + Value Context Sum ---
    k_all = [k_hist[0].astype(np.int8), k_hist[1].astype(np.int8), k_hist[2].astype(np.int8), k_rope]
    v_all = [v_hist[0].astype(np.int8), v_hist[1].astype(np.int8), v_hist[2].astype(np.int8), v_tot]
    score_vec = np.zeros(16, dtype=np.int8)
    for ti in range(4):
        t = emit_binary([0], t, 2, 10, 3, ti, RTL_VXM_VMUL, 2, 14)             # Q_rope * K[ti]
        t = emit_unary([0], t, 2, 14, RTL_VXM_REDUCE_SUM, 2, 15)                # scalar score[ti] broadcast
        t = emit_binary([0], t, 2, 15, 1, 4 + ti, RTL_VXM_VMUL, 2, 16 + ti)     # mask into 4-lane group
        sc_g = rtl_vxm_reduce_sum_vec(rtl_vxm_mul_vec(q_rope, k_all[ti]))
        mask_g = mem_w_init[0][(1, 4 + ti)]
        score_vec = rtl_sat_add_vec(score_vec, rtl_vxm_mul_vec(sc_g, mask_g))

    # Merge 4 score groups -> Bank2[20]
    t = emit_binary([0], t, 2, 16, 2, 17, RTL_VXM_VADD, 2, 20)
    t = emit_binary([0], t, 2, 18, 2, 19, RTL_VXM_VADD, 2, 21)
    t = emit_binary([0], t, 2, 20, 2, 21, RTL_VXM_VADD, 2, 20)
    # Softmax: max_s = REDUCE_MAX -> diff = SUB -> attn_w = EXP_LUT -> Bank2[22]
    t = emit_unary([0], t, 2, 20, RTL_VXM_REDUCE_MAX, 2, 21)
    t = emit_binary([0], t, 2, 20, 2, 21, RTL_VXM_SUB, 2, 21)
    t = emit_unary([0], t, 2, 21, RTL_VXM_SOFTMAX_EXP, 2, 22)

    max_s = rtl_vxm_reduce_max_vec(score_vec)
    attn_w = rtl_exp_lut_vec(rtl_vxm_sub_vec(score_vec, max_s))

    # Weighted sum over V_cache[0..3] using SXM_BROADCAST_LANE(lane=ti*4)
    prod_vs: List[np.ndarray] = []
    for ti in range(4):
        lane_sel = ti * 4
        t = emit_binary(
            [0], t, 3, 16 + ti, 2, 22, RTL_VXM_VMUL, 2, 24 + ti,
            b_sxm_op=RTL_SXM_BROADCAST_LANE, b_sxm_shift=(lane_sel << 4),
        )
        w_bcast = np.full(16, attn_w[lane_sel], dtype=np.int8)
        prod_vs.append(rtl_vxm_mul_vec(v_all[ti], w_bcast))
    t = emit_binary([0], t, 2, 24, 2, 25, RTL_VXM_VADD, 2, 28)
    t = emit_binary([0], t, 2, 26, 2, 27, RTL_VXM_VADD, 2, 29)
    t = emit_binary([0], t, 2, 28, 2, 29, RTL_VXM_VADD, 2, 28)  # attn_ctx -> Bank2[28]
    # Exact tree-reduction saturation order matching hardware: (p0+p1) + (p2+p3)
    ctx_g = rtl_sat_add_vec(
        rtl_sat_add_vec(prod_vs[0], prod_vs[1]),
        rtl_sat_add_vec(prod_vs[2], prod_vs[3]),
    )

    emit_checkpoint(0, 1, t, 2, 28, 1, "attn_ctx", ctx_g)
    t += 4

    # --- Stage 6: O-Projection (Zero-Cycle SWAP_W -> MXM_W B1) + Attention Residual ---
    grid.place(0, t, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))
    grid.place(0, t, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))  # MXM_E now active B1 = W_up!
    t_o = t + 2
    grid.place(0, t_o, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 28), dst_stream=2, dst_dir_west=0
    ))
    grid.place(0, t_o + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
    grid.place(0, t_o + 4, SLICE_MXM_W, GroqVliwInstr(
        mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
    ))
    grid.place(0, t_o + 7, SLICE_VXM, GroqVliwInstr(
        vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
        imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
    ))
    grid.place(0, t_o + 10, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 30)
    ))
    o_proj_g = rtl_quant_rne_vec(w_o.astype(np.int32) @ ctx_g.astype(np.int32), quant_shift)

    # Attention Residual: x_mid = o_proj + x_raw[0..15] -> Bank1[9]
    t = emit_binary([0], t_o + 12, 2, 30, 1, 0, RTL_VXM_VADD, 1, 9)
    x_mid_g = rtl_sat_add_vec(o_proj_g, x_raw[0:16].astype(np.int8))

    # --- Stage 7: Load W_gate -> MXM_W B0 (inactive!) + SWAP_W + Post-RMSNorm + SwiGLU FFN + Final Residual ---
    for r in range(16):
        grid.place(0, t + r, SLICE_MEM_W, GroqVliwInstr(
            mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(0, 32 + r), dst_stream=3, dst_dir_west=0
        ))
        grid.place(0, t + 4 + r, SLICE_MXM_W, GroqVliwInstr(
            mxm_op=RTL_MXM_LOAD_WEIGHT_B0, src_stream_b=3, imm16=r
        ))
    t = t + 22
    grid.place(0, t, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_SWAP_WEIGHT))  # MXM_W now B0 = W_gate, MXM_E is B1 = W_up!
    t += 2

    # Post-Attention RMSNorm on x_mid -> Bank1[11]
    t = emit_binary([0], t, 1, 9, 1, 9, RTL_VXM_VMUL, 2, 0)
    t = emit_unary([0], t, 2, 0, RTL_VXM_REDUCE_SUM, 2, 1)
    t = emit_unary([0], t, 2, 1, RTL_VXM_RMSNORM_RED, 2, 2)
    t = emit_binary([0], t, 1, 9, 2, 2, RTL_VXM_VMUL, 2, 3)
    t = emit_binary([0], t, 2, 3, 1, 10, RTL_VXM_VMUL, 1, 11)
    h_ffn_g = rtl_rmsnorm_step(x_mid_g, rms_ffn_gamma.astype(np.int8))

    # Dual-MXM Gate (MXM_W) + Up (MXM_E) -> VXM_SWIGLU -> Final Residual (+ x_mid)
    t_f = t + 2
    grid.place(0, t_f, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_READ_EAST, mem_base_addr=GroqVliwInstr.pack_mem_addr(1, 11), dst_stream=2, dst_dir_west=0
    ))
    grid.place(0, t_f + 3, SLICE_MXM_W, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
    grid.place(0, t_f + 4, SLICE_MXM_W, GroqVliwInstr(
        mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=1, dst_dir_west=1
    ))
    grid.place(0, t_f + 5, SLICE_MXM_E, GroqVliwInstr(mxm_op=RTL_MXM_ACCUM_CLEAR))
    grid.place(0, t_f + 6, SLICE_MXM_E, GroqVliwInstr(
        mxm_op=RTL_MXM_SYSTOLIC_EXEC, prec_mode=RTL_PREC_INT8, src_stream_a=2, dst_stream=2, dst_dir_west=1
    ))
    grid.place(0, t_f + 7, SLICE_VXM, GroqVliwInstr(
        vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
        imm16=encode_vxm_quant_imm(quant_shift, True, False, False),
    ))
    grid.place(0, t_f + 9, SLICE_VXM, GroqVliwInstr(
        vxm_op=RTL_VXM_QUANT_CLIP, prec_mode=RTL_PREC_INT8_RNE, src_stream_a=17, dst_stream=3, dst_dir_west=1,
        imm16=encode_vxm_quant_imm(quant_shift, True, True, True),
    ))
    grid.place(0, t_f + 10, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 32)
    ))
    grid.place(0, t_f + 12, SLICE_MEM_W, GroqVliwInstr(
        mem_op=RTL_MEM_WRITE_WEST, src_stream_a=19, mem_base_addr=GroqVliwInstr.pack_mem_addr(2, 33)
    ))
    t = emit_binary([0], t_f + 14, 2, 32, 2, 33, RTL_VXM_SWIGLU, 2, 34)
    t = emit_binary([0], t, 2, 34, 1, 9, RTL_VXM_VADD, 2, 35)  # Final Layer Output!

    gate_g = rtl_quant_rne_vec(w_gate.astype(np.int32) @ h_ffn_g.astype(np.int32), quant_shift)
    up_g = rtl_quant_rne_vec(w_up.astype(np.int32) @ h_ffn_g.astype(np.int32), quant_shift)
    final_layer_g = rtl_sat_add_vec(rtl_swiglu_vec(gate_g, up_g), x_mid_g)

    emit_checkpoint(0, 1, t, 2, 35, 2, "full_layer_out", final_layer_g)

    total_cycles, table = grid.finalize(drain_cycles=20)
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
                raise AssertionError(f"Full layer assembler roundtrip mismatch chip={c} slice={s}")

    expected_commits.sort(key=lambda r: (int(r["cycle"]), int(r["dst_chip"])))
    max_imem_depth = max(len(compressed[c][s]) for c in range(8) for s in range(NUM_SLICES))
    stats = dict(
        name=name,
        total_cycles=total_cycles,
        max_compressed_imem_depth=max_imem_depth,
        hw_loops_emitted=hw_loops,
        imem_compression_ratio=round(uncomp_cnt / max(1, comp_cnt), 2),
        expected_commit_events=len(expected_commits),
        assembler_roundtrip_verified=True,
        operators_compiled=[
            "Pre-RMSNorm(VXM MUL+REDUCE_SUM+RSQRT_LUT)",
            "8-Chip QKV GEMM + 2-Hop Tree NIM_ALLREDUCE_ADD",
            "Hardware RoPE(SXM BUTTERFLY_SWAP+rope_neg_even)",
            "Live On-Chip KV-Cache Append(MEM_W Bank 3)",
            "Causal 4-Token Attention + Softmax(REDUCE_MAX+SUB+EXP_LUT+SXM BCAST)",
            "O-Proj(Zero-Cycle SWAP_W) + Attention Residual",
            "Post-RMSNorm + SwiGLU FFN + Final Residual",
        ],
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
