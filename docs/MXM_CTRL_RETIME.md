# MBIST dispatch and two-cycle INT8 MXM

## Interface and schedule

This change starts from `6616bd0db204ac87ff0b7ae79d4e890190f7bd1f`.
The previous reset-balanced full-chip route had 33,523 SS setup paths
starting at the MBIST control register. On an APB CTRL write the new CSR
flop samples RUN, soft reset and MBIST together. Watchdog expiry and the
DMA interlock still gate issue immediately. The separate RUN indication
keeps its original meaning for PMU and DMA. The ICU now shares its fetch
qualifier with barrier entry and instruction issue. A barrier never issues
a data instruction.

The stream mux combines mutually exclusive matches. West and east MXM
operand selectors read the instruction before issue masking. Invalid
instructions still select NOP, suppress writes and cannot commit products.
The idle zero counter still observes east stream 0. In the 16×16 INT8-only
build the first edge captures all signed 8×8 products. The second edge
commits the sign-extended 20-bit reduction into the wrapping 32-bit
accumulator. Clear still takes priority over preload and MAC. A reset
flushes the pending valid and control bits. Product flops are unreset and
can switch during idle. The INT8 datapath retains zero telemetry while
using multiplication by zero directly. These choices can affect area and
dynamic power. The multi-precision datapath retains zero isolation and
registers the reduced delta.

MXM issue interval remains one cycle. Stream injection still occurs at
issue + 2 in both directions, so the 144-bit encoding and compiler latency
table are unchanged. The additive `--mxm-int8-only` option selects the
physical INT8 configuration in the programmable cluster regression.
The default cluster continues to use the original precision options.

## Evidence from rgsver (node02)

* Verilator 5.018 strict top lint passed with AXIS CDC disabled and enabled.
  VCS X-2025.06-SP1 with UVM 1.2 passed `chip_commercial` seeds 9501–9506,
  including simultaneous RUN and MBIST during March C- on 1/2/4 superlanes.
  The monitor checks all issue-valid bits and SL0 PCs. The server self-test
  passed with stories260K.
* Both eight-chip programmable builds passed seeds 9101–9106. SHA-256
  comparisons cover 21 assembly, initialization, readback and GBIN files.
  The layer GBIN contains 56,928 bytes, CRC32 `0x65f09872`. These are
  stories260K programs with a four-token attention case. They do not
  exercise a full autoregressive large-model session.

| Program | Cycles per build | Checked readbacks | CRC recoveries |
|---|---:|---:|---:|
| Dual II=2 | 366 | 960 | 0 |
| Dual II=2 with link faults | 366 | 960 | 64 |
| Dual II=1 | 273 | 960 | 0 |
| Single II=2 | 306 | 960 | 0 |
| SwiGLU hardware loop | 220 | 4 | 0 |
| Full layer | 569 | 3 | 0 |

* VCS compared all visible MXM outputs on 12,288 edges across three seeds
  against both the original RTL and an independent scalar integer model.
  This includes 4,186 issues, 1,445 back-to-back issue pairs, 521 write
  collisions and 18 reset samples. Directed cases include both accumulator
  wrap directions and in-flight reset.
* Bitwuzla BMC passed 20 steps on the CSR harness, including
  `icu_dispatch_o == (icu_enable_o && !mbist_en_o)`. Yosys 0.53+81
  passed the eight-step ICU assertions and proved 2,482/2,482 ICU
  equivalence points against the baseline. The column SAT miter compares
  an arbitrary activation and weight vector after one capture edge.
  Explicit memory mapping makes the product flops available to SAT.
* DC X-2025.06-SP4 and Formality X-2025.06 verified all five comparisons
  below. The MXM run proves the multiplier first, then the column, then
  the slice using only the previously proven module boundaries. The
  unused carry outs of sixteen DW01 adders are undriven in the mapped
  slice. Accumulator outputs are defined modulo 2^32. There were zero
  failing or unmatched compare points. Counts include hierarchical
  boundaries. The class.db run measures logic equivalence only.

| Reference | Passing compare points |
|---|---:|
| CSR | 1,218 |
| ICU | 2,562 |
| Signed multiplier | 16 |
| Pipelined INT8 column | 532 |
| INT8 slice | 9,900 |
| Total across five runs | 14,228 |

The experiment used a single CPU for sequential functional and LEC jobs
(CPU 46) and a separate CPU for the full-chip physical flow (CPU 45).
Threaded libraries were limited to one worker. The machine was shared.
See `mxm_ctrl_functional` in [the measured data](../synth/dc_fm_openroad/ppa_measured.json)
for identifiers and hashes.

## Replay

Use an existing configured shell with the original commit available,
`STORIES_MODEL` pointing to the stories260K assets, a fresh `run` under
`GROQ_RUNS`, and a site-appropriate single CPU in `OR_CPUS`.
The optional `GROQ_FM_LOCAL_IPV4` follows the sampler launcher and is
only used on nodes with inconsistent local hostname resolution.

```bash
set -euo pipefail
flow=synth/dc_fm_openroad
mkdir "$run"
bash "$flow/run_step0.sh" "$run/chip"
python3 -B uvm_tb/vcs/run.py --out "$run/int8" --jobs 1 --mxm-int8-only prog_cluster
python3 -B uvm_tb/vcs/run.py --out "$run/orig" --jobs 1 prog_cluster
python3 -B "$flow/check_mxm_programs.py" "$run/orig/prog_cluster" "$run/int8/prog_cluster"
bash "$flow/run_mxm_retime.sh" "$run/retime"
sby -d "$run/csr" formal/csr_ctrl/proof.sby
yosys -s formal/prove_icu_slice.ys
bash "$flow/prove_mxm_ctrl.sh" "$run/proof"
bash "$flow/run_mxm_ctrl_lec.sh" "$run/lec"
```

## Cross-tool equivalence on predictive ASAP7

The standalone builds use Yosys 0.53+81 with slang, the explicit sequential
pin map, ABC at 1,200 ps, the TT combinational models and the checked
sequential model. Formality X-2025.06 ran on CPU 46 with one worker on
node02. The results below cover individual blocks. The 1,200 ps mapping
target is not a measured frequency.

| Module | Reference checked against mapped gates | Passing points |
|---|---|---:|
| CSR | RTL | 1,218 |
| ICU | RTL | 2,562 |
| Signed 8×8 multiplier | RTL | 16 |
| INT8 column | Arithmetic normalization and Formality | 276 |
| INT8 slice | Arithmetic normalization and Formality | 9,884 |

All five comparisons have zero failing and zero unmatched compare points.
The sum of 13,956 includes overlapping scopes. The unmodified RTL-to-gate
column and slice jobs each reached the external 1,300 s budget (exit 124).
Matching by itself did not establish their equivalence. The following
steps use the **same two implementation files** as the timed-out jobs.

1. The original reduction adds each of sixteen signed, sign-extended
   products exactly once in 20 bits. Its exact result ranges from
   −260,096 to 262,144. The proof generator requires that expression and
   its intermediate widths. It changes only this reduction in a temporary
   reference. The multiplier, product registers, accumulator, controls
   and architectural outputs are unchanged.
2. A SAT miter on three arbitrary 20-bit words verifies the identity
   `a + b + c = (a XOR b XOR c) + (majority(a,b,c) << 1)` modulo 2^20.
   Each of fourteen compressions consumes three live words and produces
   two. The generator rejects missing or repeated terms and requires
   exactly the last sum and carry to remain. The final addition therefore
   preserves the original result. The standalone column and the slice
   use different group orders matching the observed Yosys compressor
   schedules. The grouping influences proof cost only.
3. Formality compared each generated reference to the original flat
   mapped implementation without black boxes. The complete slice check
   took 1,048 s. A separate generic `synth -noabc` to mapped check passed
   276 and 9,884 points respectively, including DFF inversion and ABC.
   These repeated checks are excluded from the total above.

The first slice normalization reused the standalone grouping and timed
out. A hierarchical replay also produced different parent gates, and a
composed reference did not finish within 3,200 s. Neither experiment is
used as a pass. The adopted flow checks each generated implementation
directly, records all input hashes and retains the SAT and Formality logs.
The machine-readable entry is `mxm_ctrl_asap7_lec`. No PDK data is stored
in this repository.

```bash
# Use a new directory, an existing ASAP7_PDK and the same environment as above.
bash "$flow/run_mxm_ctrl_asap7_lec.sh" "$run/asap7"
for block in groq_mxm_col_int8 groq_mxm_slice; do
    bash "$flow/run_asap7_flat_equiv.sh" "$block" \
        "$run/asap7/$block/${block}_mapped.v" "$run/flat_$block"
done
```

To replay the original direct attempt set `MXM_DIRECT_LEC=1` and select
one block after the output directory. A direct attempt may require a
longer external time budget.

## Full-chip follow-up

The [PC and activation fanout results](CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout)
use the two-cycle INT8 implementation above. Global-route hold and
electrical checks pass at TT and SS. Both product capture and reduction
still violate setup at 1200 ps. The directed reports separate these
paths from the independent address-to-CSR telemetry path.

## West-column carry selection experiment

At `pcfix04/route`, SS reduction ends at `_1109794_`. Its inverted
Q output drives `_1088155_` and then `mxm_w_accum_vec[319]`, the sign
bit of column 9. This motivated a separate experiment with the existing
16-row registered-product [INT8 column](../rtl/groq_mxm_slice.sv) and
a 32-bit accumulator with clear, preload, execute and hold priority.

The [probe](../formal/mxm_column_probe.sv) adds the low 20 bits and
precomputes the high 12 bits unchanged, incremented or decremented.
The high correction is low-word carry minus the sign bit of the delta.
Yosys proved equality with the original modulo-2³² sum for all 52
input bits. The proof is combinational and covers arbitrary deltas.

| Single-column test | Mapped cell area (µm²) | TT setup (ps) | SS setup (ps) | Worst destination |
|---|---:|---:|---:|---|
| Direct | 864.258660 | −55.6130 | −692.6779 | acc[31] |
| Split | 865.352160 | +1.6133 | −616.6888 | acc[30] |

This is a controlled implementation experiment at 1,200 ps using
Yosys 0.53+81, the predictive ASAP7 RVT libraries, OpenSTA 2.6.0,
ideal clocks and no wire RC. Each timing query launches from the
256 product flops. Both mappings use the same RTL column. Neither
includes a full slice, physical buffering or the chip's clock tree.
The extra 1.0935 µm² buys 57.2263 ps TT and 75.9891 ps SS in this
test. SS still fails and TT has little margin. Production RTL retains
the direct accumulation for the paired chip comparison.

Run with the [WSL tool setup](WSL_RECOVERY.md), native `sta` on PATH
and the same prepared `ASAP7_PDK`. Local evidence is in `acc01/`.

```bash
bash synth/dc_fm_openroad/run_mxm_column_probe.sh "$run/column"
```

## Weight-bank select loads before placement

[Six follow-up trials](CHIP_FANOUT.md) distribute both selector polarities and track unrestricted launches at the same 8,192 product pins. The load measurements below describe the original maps.

The worst product-input path in the two targeted corners starts at the
east MXM weight-bank select in four successive full-chip maps. In the
`c0a1398` map the launch flop is `_0974867_` and the first inverter is
`_0952662_`. The latter drives `mxm_e_active_bank_unused`. Despite its
name, the mapped net selects a bank for the parallel INT8 products.
The RTL [weight mux](../rtl/groq_mxm_slice.sv) uses the same state for
background preload and the visible active-bank indication.

The [netlist check](../synth/dc_fm_openroad/chip_bank_select.py) finds
both MXMs by connectivity. It verifies each map hash against its STA
inputs, checks that the TT and SS launches traverse the identified
flop and inverter, and counts input pins directly attached to each net.
The maps have the recorded hashes for `e5565ee`, the zero-count revision,
`164467d` and `c0a1398`. Instance names change. The counts are identical
for east and west and for all four maps.

| Select net per MXM | Dominant input pins | Other pins | Total |
|---|---:|---:|---:|
| Inverted DFF output | 2,048 OR2x2 | 136 including the inverter input | 2,184 |
| Positive inverter output | 2,048 OAI21x1 | 133 | 2,181 |

The dominant 2,048 pins per polarity match the 16 × 16 × 8 weight
bits. In the SS product search the unbuffered flop and inverter account
for 6,671.5298 and 30,790.2832 ps respectively. At TT their reported
delays are 4,386.5464 and 74,234.4062 ps. These loads are far outside
ordinary cell characterization. Do not infer silicon frequency or
corner ordering from those extrapolated delays.

A physical trial should distribute both polarities, keep load and swap
semantics consistent with the selected read bank, and recheck every
endpoint. A change to the registered product schedule would require a
separate compiler and reference-model review. This audit makes no change
to the netlist, cycle count or timing constraints.

```bash
python3 -B synth/dc_fm_openroad/chip_bank_select.py "$mapped" "$sta_dir"
```

The four reports are in `bank01` under the WSL recovery root. The compact
record is [`mxm_bank_select_preplacement`](../synth/dc_fm_openroad/ppa_measured.json).
