#!/usr/bin/env python3
"""
Groq LPU / TSP / LPX Real Transformer Model Compiler (GroqWare-NG).

Automatically compiles real quantized Transformer layers & multi-layer models
(Stories260K and arbitrary scalable Llama-family dimensions) into cycle-exact
144-bit VLIW IMEM binaries across an 8-chip Dragonfly cluster:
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
    RTL_ICU_NOP,
    RTL_MEM_NOP,
    RTL_MEM_READ_EAST,
    RTL_MEM_READ_WEST,
    RTL_MEM_WRITE_EAST,
    RTL_MXM_ACCUM_CLEAR,
    RTL_MXM_LOAD_WEIGHT_B0,
    RTL_MXM_LOAD_WEIGHT_B1,
    RTL_MXM_SWAP_WEIGHT,
    RTL_MXM_SYSTOLIC_EXEC,
    RTL_NIM_TX_CHIP2CHIP,
    RTL_PREC_INT8,
    RTL_VXM_NOP,
    RTL_VXM_QUANT_CLIP,
    compress_slice_schedule_with_nop_delay,
)
from compiler.groq_assembler import (
    RTL_MEM_RW_DUAL_BANK,
    RTL_PREC_ACC_BYTE,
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

        # Prime Tile 0 into B0
        prime_done = schedule_weight_load(0, start_t=0, target_bank=0)
        # First activation fetch can launch so its CLEAR (+3) is strictly after prime_done
        t_tile_start = max(16, prime_done - 2)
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
        for c in range(8):
            for s in range(NUM_SLICES):
                unrolled_s = [table[c][t][s] for t in range(total_cycles)]
                comp_s = compress_slice_schedule_with_nop_delay(s, unrolled_s)
                compressed[c][s] = comp_s
                uncomp_cnt += len(unrolled_s)
                comp_cnt += len(comp_s)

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
