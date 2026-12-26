# Registering eight-entry instruction row selects with the PC

In the [fanout trials](CHIP_FANOUT.md), the worst launch at every
registered INT8 product was one of four PC bits. The [first IMEM
predecode](IMEM_PREDECODE.md) shared row logic across each word, but
these bits still had a combinational path through selection of the
instruction, data selection and multiplication. This implementation
moves row decoding to the input side of a register.

See [eight-row timing](ICU_ROW_TIMING.md) for the cross-map comparison,
including the setup regression through effective ICU enable.

## Architectural contract

For a chip with eight rows and three address bits, superlane zero supplies
the shared IMEM with eight 8-bit masks in addition to the full eight
16-bit PCs. Reset selects row zero. Each updated PC and mask are written
together. A sequential step uses equality with each row's predecessor,
including `16'hffff` for row zero. An immediate or saved loop redirect
uses equality with the chosen destination. Stalls and HALT hold both
registers. No PC is truncated to generate a mask.

For every sampled state after reset, bit `a` of the mask for slice `s`
equals `pc[s] == a` for a legal row. A PC of eight or greater produces
no hit. The full PC independently drives the out-of-bounds flag. The
memory still returns the complete slice-specific HALT instruction in that
cycle. An unknown PC cannot select a word. A write to the current row
updates the visible instruction after the write edge.

This changes neither issue timing nor the 144-bit ISA. The dispatch,
barrier, 16-bit loop targets, memory array and write enables are unchanged.
Standalone ICU, LPU and IMEM modules default to `P_PC_ROW=0`. They now
have trailing row ports. The SoC selects the registered mode automatically
only for the eight-row configuration. Other depths and the eight-chip
programmable cluster retain binary fetch. The public SoC interface is
unchanged. This is an engineering choice for the reduced storage map,
with no claim about proprietary Groq implementation details.

## Verification

The local runs used WSL Ubuntu 24.04 on `HC-202609011030`, with jobs pinned
to CPU 16 or 17, one worker per tool and no GPU. The source baseline was
`c1ea2fd`. Run files are under `/home/ubuntu/groq_runs/recovery_e5565ee/pcrow01`.

| Check | Observed result | Evidence directory |
|---|---|---|
| Verilator 5.054, unfiltered `-Wall` | Both AXIS CDC configurations passed | `chip1` |
| VCS X-2025.06-SP1, UVM 1.2, eight-row chip | 6/6 seeds 9501–9506 | `chip1/vcs` |
| Stories260K software self-test | Passed | `chip1/server.json` |
| Independent ICU and IMEM four-state VCS test | 311 clock edges, 5,048 slice checks, 234 writes, 123 out-of-bounds checks including 20 with unknown PCs | `row1` |
| Binary IMEM test | Current and historical sources passed depths 1, 7, 8 and 256 | `test_current`, `test_legacy` |
| Eight-chip compatibility | Default 6/6, INT8 6/6. All 21 program/input/readback hashes matched the earlier run. The full Transformer layer still takes 569 cycles | `cluster` |
| Historical ICU equivalence to `6616bd0` | 2,482 points in each row mode | `prove_mxm_ctrl2` |
| Historical binary IMEM equivalence to `85e3894` | 10,376 points | `prove_imem_fetch2` |

The new [four-state test](../uvm_tb/vcs/pc_row/tb.sv) uses binary addressing
and hand-encoded 144-bit instructions. It checks the fetched and issued words,
PC, row, HALT, barrier and delay state before and after active edges. Cases
include two nested loop slots, immediate overrides, saved out-of-range
targets, unknown address bits, external notification while issue is disabled,
same-address writes and asynchronous restart.

### Proof boundaries

Yosys 0.53+81 with the slang frontend proved the ICU row invariant with
reset, release and single-step induction. Instructions, notifications,
enable and adjustments remain arbitrary. SAT witnesses cover all eight
legal rows, out-of-range PCs, wraparound, barrier wait and release. The
ICU-only wrap witness supplies an arbitrary instruction while out of range.
A connected IMEM would supply HALT. The proofs use two-state sampled
reset semantics. The VCS test separately exercises four-state behavior.

The consumer proof supplies the independently computed `8'd1 << pc`.
It checks the binary-address word and out-of-bounds status for arbitrary
storage contents, reset of all 9,216 bits, and write or retention of every
word after one transition. The first unsimplified write query was stopped
after six minutes with no result. Lowering and optimizing the Boolean
logic reduced the query from 994,147 to 381,455 variables. All three
queries then passed with the same properties.

| Enabled block | DC X-2025.06-SP4 and Formality X-2025.06 | Yosys ASAP7 and Formality X-2025.06 |
|---|---:|---:|
| ICU, including 64 new row outputs | 2,690/2,690 | 2,690/2,690 |
| IMEM with the proven row interface | 10,376/10,376 | 10,376/10,376 |

All four comparisons have zero unmatched points. DC uses `class.db` for
structural checks. The ICU comparison reads its native SVF. The IMEM
comparison maps the actual enabled module first. A verification shell
then drives the mapped module with the proven row relationship for an
arbitrary full PC. An independent binary-address memory model provides
the reference. The extra shell changes hierarchy, so the DC IMEM SVF is
saved but not consumed. The IMEM result excludes illegal externally
injected multi-hot masks. It covers every PC and independent host write,
including out-of-range fetch. No full-chip RTL-to-gate LEC is inferred.

The old Yosys comparison scripts initially rejected the extra ports.
They now remove only the additional ICU output for the historical
comparison and check that the disabled IMEM row input has no load.
The enabled ports are verified separately above. The first failed
attempts and all subsequent reports were kept. VCS issued its WSL kernel
warning. The historical eight-chip builds and the new runs both report
eight partial instance connection warnings at the LPU integration.

### Eight-row map and disabled-port follow-up

The reduced single-superlane FF-storage map enables the row outputs. Yosys
mapped 779,135 cells with a library area of 103,001.5035 µm². The map ran
for 19 min 38 s and peaked at 4,727,784 KiB RSS. These figures exclude
placement, clock trees and wiring. This trial uses the ICU file with SHA-256
`a087bbf2137d0c61587389014f63d40eef9875f68475fbe5070bb947baff68b1`.

A separate **disabled** ICU cross-tool run (`legacyCross`) had 2,626
passing points but 64 unmatched reference registers on the unused output.
The strict wrapper correctly rejected it. A separate experiment driving
that output directly to zero passed with zero unmatched points in both
modes (`checkport`, `checkrow`). This trial map predates that change.

### Constant output in disabled mode

The first chip map is reproducible from `d9d2b81`. Its eight-row ICU is
enabled. The subsequent source routes state through an internal signal and
drives the disabled port with a continuous constant. This defines the port
before the first reset even in a four-state simulation. The expanded test
trips on the earlier source at time 1 ns (`port_fail_A`). It passes on the
corrected version (`row3`), also comparing PC, valid and issue words between
the two modes before and after active edges. The new ICU source SHA-256 is
`d98c64aea223f73515a3592a6186a751f0b396e34639ac806d5885eb371e8f91`.

On the corrected source both DC and ASAP7 Formality runs passed with zero
unmatched points for the disabled ICU (2,626), binary IMEM (10,376) and
enabled ICU (2,690). See `legacyDC`, `legacy2`, `dc2` and `cross2`.
The enabled IMEM source is unchanged. Both Verilator builds, chip 6/6 and
the software test passed again in `chip2`. The two cluster runs in
`cluster2` passed 6/6 each with an identical 21-file manifest. Both
historical ICU comparisons, column SAT and the row invariant passed again
in `prove_mxm_ctrl3` and `pcprove2`. A standalone ICU remap changed bytes,
so the chip mapping figures above apply only to the first source.

## Reproduce

Use the [configured WSL environment](WSL_RECOVERY.md), the existing
ASAP7 library tree, a free CPU and a new run directory.

```bash
set -euo pipefail
export OR_CPUS=${OR_CPUS:?select one available CPU}
flow="$PWD/synth/dc_fm_openroad"
mkdir "$run"
bash "$flow/run_step0.sh" "$run/chip"
bash "$flow/run_icu_pc_row.sh" "$run/row"
bash "$flow/run_imem_fetch.sh" "$run/binary"
bash "$flow/prove_mxm_ctrl.sh" "$run/history_icu"
bash "$flow/prove_imem_fetch.sh" "$run/history_imem"
GROQ_PC_ROW=1 bash "$flow/run_mxm_ctrl_lec.sh" "$run/icu_dc" groq_icu_slice
GROQ_PC_ROW=1 bash "$flow/run_mxm_ctrl_asap7_lec.sh" "$run/icu_asap7" groq_icu_slice
GROQ_PC_ROW=0 bash "$flow/run_mxm_ctrl_lec.sh" "$run/binary_dc" groq_icu_slice groq_lpu_imem
GROQ_PC_ROW=0 bash "$flow/run_mxm_ctrl_asap7_lec.sh" "$run/binary_asap7" groq_icu_slice groq_lpu_imem
bash "$flow/run_imem_pc_row_lec.sh" "$run/imem_qualified"
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --out "$run/default" --jobs 1 prog_cluster
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --out "$run/int8" --jobs 1 --mxm-int8-only prog_cluster
python3 -B "$flow/check_mxm_programs.py" "$run/default/prog_cluster" "$run/int8/prog_cluster"
```

The machine-readable evidence is under `icu_registered_imem_row` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).
