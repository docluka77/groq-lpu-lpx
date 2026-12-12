# Synchronous shared-weight decode

groq_decode_pool admits a nonempty mask at an idle token boundary. Each
configured lane owns a context, KV and nonmatrix state. All lanes share
one physical eight-chip matrix cluster. Keep requests stable through
grant. Restart each user before first use and after replacing the model.
Admission stays closed until every member has retired all 16 blocks.
A compact row table maps sparse grants to dense activation rows 16..31.
The final row advances the tile counter. Output service rotates after
each accepted block. Set stress_crc_i low for normal operation.

## Storage and overlap

Each of eight 128-bit logical shards holds 131 tiles of 16 rows. Nine
physical banks each use two RM_IHPSG13_1P_2048x64_c2_bm_bist macros.
For tiles 0..23 the shard whose ID is the low three tile bits is stored
in the ninth bank. The three overflow tiles occupy those vacated slots.
Only eight banks read per cycle. The result waits when the destination
is not ready. The 262 KiB image occupies 288 KiB of physical capacity.
The two MEM_W pages use rows 0..15 and 32..47. Fetch the next tile after
the first eight-way issue, suppressing fills on VLIW memory cycles. The
page switches only after all fills, all results and pipeline drain.

## Reproduce

Set STORIES_MODEL as in stories_decode and VIEWS to the IHP directory
containing the 2048x64 wrapper and core_behavioral_bm_bist models.
Run from the repository root with a new results directory.

```sh
python3 -B uvm_tb/vcs/run.py decode_pool decode_batch --jobs 1 --out results
bash formal/weight_map/run.sh proof
```

The VCS suite uses the 16-context elaboration. Seeds 8930..8933
use two successive masks with 2, 4, 8 and 16 active users, respectively.
Seed 8934 uses AAAA, DDDD, 7777. Every lane retires exactly twice, with
different histories when the second and third masks form. Seed 8935
runs a single user. This exercises dynamic width on one implementation.
It is a two-position fixed-model comparison, not a 16-stream long rollout.
check.py audits each ID, per-mask membership and transmission totals.
The UVM scoreboard checks 46 stages, every 512-way score vector, route,
tag and cycle. For every nonterminal tile, all 16 weight beats must be
accepted during RUN on the inactive page. An independent SMT check
compares two symbolic addresses and checks conflict-free bank selection.

| Active users | Retired | Cycles with image load and drain | Overlapped weight beats |
|---|---:|---:|---:|
| 1 | 2 | 48,722 | 4,160 |
| 2 | 4 | 51,943 | 4,160 |
| 4 | 8 | 58,483 | 4,160 |
| 8 | 16 | 72,398 | 4,160 |
| 16 | 32 | 99,935 | 4,160 |
| 8,12,12 | 32 | 108,268 | 6,240 |

The two-user clean baseline (seed 8923) retired four in 56,128 cycles.
The clean pool run has 98 stalled output cycles versus 115 originally.
Wider runs inject one CRC failure per chip and tile. Do not interpret
these short, differently stalled measurements as steady-state frequency
or comparable to a commercial LPU.

## Mapped storage block

With Yosys/slang and OpenSTA on PATH, set VIEWS for nominal libraries
and the functional macro, CORNERS for SS/FF cells and SRAM_CORNERS
for the corresponding 2048x64 libraries. All paths should be absolute.
Use sg13g2_stdcell at 1.08 V 125 C, 1.20 V 25 C and 1.32 V -40 C.
The fast SRAM is specified at -55 C.

```sh
P=uvm_tb/vcs/decode_pool/ppa
bash "$P/synth.sh" mapped
python3 -B "$P/audit.py" mapped
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_store +define+FUNCTIONAL \
    "$UDP" "$VIEWS/sg13g2_stdcell.v" "$VIEWS/RM_IHPSG13_1P_core_behavioral_bm_bist.v" \
    "$VIEWS/RM_IHPSG13_1P_2048x64_c2_bm_bist.v" mapped/conditioned.v "$P/tb_store.sv" -o simv
./simv
```

UDP points to the matching IHP sg13g2_udp.v. The functional mapped
test writes all 16,768 words, then visits every parallel row using
a stride of 37. No SDF is applied. Pin buffering is a separate mapped
netlist step. Reapply it when resynthesizing. The unbuffered address
driver exceeded the library slew table, and the first delay experiment
had negative hold slack. Three non-inverting delay stages, branched
input buffers and a two-level macro clock feed produced these results.

| Corner | Store setup slack ns | Store hold slack ns | Pin slew range ns |
|---|---:|---:|---:|
| SS | 10.4783 | 0.1837 | 0.0380..0.5212 |
| TT | 14.2701 | 0.1233 | 0.0248..0.3411 |
| FF | 16.4382 | 0.0794 | 0.0171..0.2381 |

The storage netlist uses 18 macros, 8.869280 mm² before and 8.890677
mm² after 1,026 inserted cells. One asynchronous 2,096-deep bit column
from the older inferred storage maps to 2,096 dfrbpq_1 cells plus logic,
0.186164 mm² and 15.4046 ns SS setup slack. Replicating just the flops
at 48.9888 µm² each across 1,024 bits costs 105.145 mm² under this
standard-cell mapping. Decode logic can be shared, so the full old area
is not extrapolated. The new synchronous path has a different cycle
boundary. The 20 ns block analysis uses 0.1 ns input slew, zero I/O
delays, 5 fF output loads and no wire parasitics. The area and timing
exclude the rest of the cluster and replicated per-user decoder logic.
