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
