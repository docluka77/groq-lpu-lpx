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
