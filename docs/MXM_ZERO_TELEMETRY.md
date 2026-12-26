# Same-cycle INT8 zero-skip telemetry

## Contract

At `e5565ee`, the routed SS setup path at −3702.1133 ps went from
`pc_sl[101]` through the IMEM range check, raw activation selection and
the zero count to `csr_prdata_o[25]`. The APB access has no wait state.
Delaying the count by one cycle would also change PMU accumulation and
the minimum across superlanes that the droop controller samples.

The [INT8 selector](../rtl/groq_mxm_zero_select.sv) counts zero bytes in
each candidate 128-bit stream with a balanced tree. Five-bit counts are
selected using bits 111:107 of the raw instruction. This trades replicated
logic for moving byte tests and additions off the SID path. The [core](../rtl/groq_lpu_top.sv)
uses the new logic at both MXMs only in the 128-bit INT8-only configuration
with up to 16 streams per direction. FP8 signed zeros and FP16 pair semantics
retain their original logic. The multiplier and weight data paths still
have their own stream selectors.

| Condition | What the counter sees |
|---|---|
| Issued slice word | The selected payload, including held data on invalid streams, even for non-EXEC operations |
| Issue masked, including a barrier or stall | East stream 0, as for an all-zero instruction |
| SID absent in a reduced fabric | All-zero payload, or 16 zero bytes |
| APB `0x060` | SL0 W+E in bits 31:24, with the same cycle's VXM maximum and sum |
| PMU `0x07c` | SL0 total while enabled and not all halted. Clear on soft reset and hold on overflow |
| Droop controller | Existing registered minimum of W+E across superlanes |

There is no new state, no change in when instructions issue and no new
compiler latency. The project 144-bit word and two-cycle MXM remain intact.

## Evidence on HC-202609011030

The [recovery run](WSL_RECOVERY.md) supplies tool versions and inputs.
Logs for this change are under `~/groq_runs/recovery_e5565ee`. A pinned
job on logical CPU 6 ran the functional checks. CPU 7 handled SAT and
mapping checks. All numerical libraries used one worker and GPU was off.

- `p1step01` passed both unfiltered Verilator `-Wall` CDC configurations,
  six VCS/UVM chip seeds and the Stories260K service self-test. The expanded
  [testbench](../uvm_tb/vcs/chip_commercial/tb.sv) uses dispatched words
  and raw stream payloads to check W/E counts at the clock edge. It models
  the PMU with a 33-bit sum and checks the APB access before NBA updates.
  The new program sends INT8 0x80 bytes east and 0x13 bytes west with
  five and two zero bytes. The 1/2/4-superlane tests each observed 7
  while active, 32 while stopped and a stopped total of 212. Running the
  same testbench against the original `e5565ee` RTL in `old_monitor` gave
  the same results. This stimulus does not reach a 32-bit PMU overflow.
- `p1clusters` passed seeds 9101–9106 in each of the default and INT8-only
  eight-chip builds. The cross-comparisons between baseline and candidate
  matched all 21 program files and the six execution tuples. Full layer
  569 cycles, 3 readbacks, 56,928-byte GBIN, CRC32 `0x65f09872`. The
  original MXM regression passed 12,288 edges against `6616bd0` and a
  scalar model. That regression checks arithmetic, not the new selector.
- `zero02` proved the [combinational comparison](../formal/compare_mxm_zero.sv)
  with 4,096 unrestricted payload bits. One proof covers idle with arbitrary
  SID. Another 32 cover all issued SIDs for 16/16 and asymmetric 3/5 east/west
  configurations together. This is a two-state proof. The first miter
  (`zero01`) gave a counterexample for west 0. Its reference selected zero
  for SID 16 with a nonzero west byte. The reference now checks direction
  separately and compares explicitly sized indices. The DUT was unchanged.
- `p1lec` passed direct DC-to-RTL Formality on all five selector output
  bits using native SVF and `class.db`. `p1cross02` passed direct RTL vs
  Yosys-mapped predictive ASAP7 gates for the selector. The first attempt
  (`p1cross`) left 4,096 primary inputs unmatched per side. The mapping
  now pairs each packed array bit [stream][bit] to [128 × stream + bit].
  All 4,102 inputs match with no input constraints. The mapped Verilog
  SHA-256 was identical before and after fixing port correspondence.

These are targeted checks. The five selector outputs are a separate block
proof from the whole chip and from the normalized arithmetic checks on MXM.

## Replay

Use the environment in [WSL recovery](WSL_RECOVERY.md) with a prepared
`ASAP7_PDK`. The chip and cluster commands there run the expanded tests
on a current checkout. Check each build in its own fresh directory.

```bash
set -euo pipefail
flow=synth/dc_fm_openroad
run=$(mktemp -d "$GROQ_RUNS/telemetry.XXXXXXXX")
bash "$flow/prove_mxm_zero.sh" "$run/sat"
bash "$flow/run_mxm_ctrl_lec.sh" "$run/dc" groq_mxm_zero_select
bash "$flow/run_mxm_ctrl_asap7_lec.sh" "$run/cross" groq_mxm_zero_select \
  groq_csr_ctrl groq_icu_slice groq_mxm_mul8s groq_mxm_col_int8 groq_mxm_slice
```

## Full-chip comparison before placement

The older [selected GRT result](CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout)
has a physical fanout ECO, clock trees, buffers and estimated wire RC.
The comparison here starts earlier. It uses two **unplaced mapped netlists**
of the same single-superlane chip. OpenROAD initializes the floorplan and
literal ties, applies the real I/O constraints and stops before placement.
Clocks are ideal. There is no wire RC, CTS, resizing or fanout repair.
The core and AXIS host periods remain 1200 and 2400 ps. Both designs use
the same ten RVT Liberty files, tool build, Tcl and SDC commands.

The baseline netlist came from `top02/grt/chip_top_v2_lpx_7nm` in the
original experiment and matches SHA-256 `67ec732070c40eceb6f0848453ee984de2e40233b99e5bfa16ac783b142e1f93`
recorded in `pcfix04/route/inputs.sha256`. The candidate is the RTL of
`97cd8bc`, including the precomputed counters. Both use 4 banks per memory
slice, 3 address bits, 8 IMEM entries, dual INT8 MXMs, pipelined VXM and
sampler, LPX engines and AXIS CDC. The 1 KiB of logical MEM payload is
synthesized storage. No hard SRAM macro is used in these netlists.

### Directed setup slack (ps)

Positive changes indicate greater slack. PC101 goes through bit 5 of the
east MXM PC. The second search includes every PC bit of the two MXMs.
The destination for the first three searches is the variable part of the
SL0 zero count at APB read data bits 29:24. Each W/E count is at most 16,
so bits 31:30 of this sum are constant. The third search permits **any**
launch to those output bits, including other registers in the APB read mux.
The four additional searches locate one MBIST flop, ICU enable and 8,192
registered products afresh in each netlist. The searches overlap.

| Directed search | TT old | TT new | Δ TT | SS old | SS new | Δ SS |
|---|---:|---:|---:|---:|---:|---:|
| PC101 → APB | -1631.1969 | -269.7178 | +1361.4791 | -3103.1165 | -1016.1977 | +2086.9188 |
| Any MXM PC → APB | -12322.3926 | -10954.1367 | +1368.2559 | -12916.4746 | -10765.4941 | +2150.9805 |
| Any launch → APB | -12322.3926 | -10954.1367 | +1368.2559 | -12916.4746 | -10765.4941 | +2150.9805 |
| MBIST launch | -10965.8008 | -11090.8584 | -125.0576 | -11198.6992 | -10772.8779 | +425.8213 |
| Through ICU enable | -9251.7100 | -9253.9570 | -2.2470 | -8831.0713 | -8822.5664 | +8.5049 |
| Into registered product | -78038.9922 | -78037.7734 | +1.2188 | -37202.4492 | -37199.9883 | +2.4609 |
| From registered product | -91.4588 | -90.7785 | +0.6803 | -762.0038 | -758.6248 | +3.3790 |

[Structural tracing](../synth/dc_fm_openroad/chip_zero_cone.py) finds all
128 west and all 128 east selected activation bits in the old combinational
fanin of these outputs. It finds **zero of 256** in the new one. All 256
nets still exist. Both exports also pass identification of all 280 original
PC and operand fanout roots. The PC101 path now ends on bit 29 instead of
25 in both corners. The worst of the 32 PC bits remains PC98, which also
wins the unrestricted APB search. None of these setup searches passes.
MBIST and ICU lose 125.0576 and 2.2470 ps respectively at TT. The product
and reduction improvements are too small to establish a useful gain.

The exported standard-cell count grows from 778,570 to 785,122 (+0.84%).
Yosys reports 779,215 and 785,769 objects including 645 and 647 scope
markers. Area before materializing literal ties grows from 102,938.38668
to 103,749.23880 µm². OpenROAD reports 107,958.7764 and 108,775.4022 µm²
with ties (+0.76%). This is summed cell area. Die area and routed density
for the candidate are still unknown.

The completed `p1cross02` run passed six ASAP7 cross-tool checks with
no unmatched points. Direct RTL comparisons cover the selector (5), CSR
(1,218), ICU (2,562) and signed multiplier (16). The INT8 column (276)
and slice (9,884) use SAT-checked arithmetic normalization. The total of
13,961 passing points spans overlapping modules. Full-chip RTL-to-gate
equivalence remains open.

The baseline SS worst MXM-PC path alone spends 4,052.0737 ps and
6,218.3848 ps on two unbuffered inverters. Large loads can drive these
estimates outside the characterized range. Even the ordering of the
two corners on the worst product path is unreliable at this stage.
These checks indicate logic sensitivity. They cannot be compared numerically
with the earlier routed WNS or used to infer chip frequency, electrical
closure, congestion, hold, power or signoff.

### Evidence and next physical steps

The comparator rejected eight negative controls, including identical maps,
changed core or host periods, I/O constraint drift, a changed tool version,
a changed Liberty hash, the wrong corner and an out-of-range endpoint.
Only disposable copies were modified. The original reports reproduced the
recorded JSON byte for byte.

The reference run is `sta_ref02`, the new mapping is `map01` and the
candidate timing run is `sta_new01`. See `paired.json` in the WSL run root.
The initial native run `sta_ref01` could not load the tie helper through the
container path. The launcher now sets `OR_FLOW_DIR` for a native host and
retains the container default. The full-chip mapper and slice proof were
initially pinned to individual CPUs 6 and 7. Their main processes moved
to 14 and 16 respectively when the original CPUs became busy. No increase
in concurrent worker count was made. Local services and other projects
were active during the run.

The old `top02/resources.log` records an observed OpenROAD RSS of
18,616,140 KiB (17.75 GiB). The local WSL instance has 15 GiB RAM and
the original host was heavily loaded and short of disk. A fresh global
route, reset-tree check, physical fanout repair and timing/electrical
audit are outstanding. Recompute the physical targets on the new netlist
before reusing any ECO. The prior 361-cell change count is route-specific.

The old SS ICU and MBIST searches share endpoint `_0913915_`. In the
archived map, its QN `_0187737_` feeds both the write feedback and read
mux. The data driver traces via `_0912611_` and `_0912610_` to
`mem_e_wr_data[12]`. Address and ready logic identify east bank 1,
sub-macro 0, word 7, data bit 12. The next control experiment should
examine write qualification, bank/address selection and MBIST priority.
Changing parity generation alone does not cut this data path.

### Reproducing the measurements

Start with a prepared ASAP7 tree including `lib_unpacked`, LEF and the
OpenROAD track and RC scripts. The new `chip_map` mode exits after Yosys
writes the netlist. The original `fullchip` mode retains its physical flow.
Use a native OpenROAD binary with its environment configured. Run on the
same host with a single selected CPU. For a fresh baseline, apply the
mapping launcher to an isolated checkout containing the `e5565ee` RTL
and SRAM sources or use the archived map with the hash above.

```bash
set -euo pipefail
flow=synth/dc_fm_openroad
export OR_CPUS=${OR_CPUS:?select one available CPU}
run=$(mktemp -d "$GROQ_RUNS/map_compare.XXXXXXXX")
bash "$flow/run_asap7_7nm_signoff.sh" "$run/map" chip_map
new="$run/map/chip_top_v2_lpx_7nm/groq_lpu_chip_top_mapped.v"
python3 -B "$flow/chip_zero_cone.py" "$BASELINE_MAPPED" >"$run/cone_old.json"
python3 -B "$flow/chip_zero_cone.py" "$new" >"$run/cone_new.json"
bash "$flow/run_chip_map_sta.sh" "$BASELINE_MAPPED" "$run/baseline"
bash "$flow/run_chip_map_sta.sh" "$new" "$run/candidate"
python3 -B "$flow/compare_chip_map_sta.py" "$run/baseline" "$run/candidate" >"$run/paired.json"
```
