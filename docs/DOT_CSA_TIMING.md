# DOT carry-save reduction at 1200 ps

The 16-lane trial improves worst setup slack at both corners. Keep the
default engine and the [F buffer map](CHIP_FIFO_TIMING.md) for now.
Even after repairing the FIFO load, this experiment leaves more failing
core endpoints and a larger total deficit than F. Both corners fail.

## RTL and scope

Apply [the signed alignment change](../synth/dc_fm_openroad/dot_signed_scale_trial.patch)
and then [the reduction patch](../synth/dc_fm_openroad/dot_csa_trial.patch).
The baseline is `d2cedc1`. Its production RTL and SRAM inputs match
`4ab2e8c`. The signed intermediate C+ includes the E4M3 scale correction.
The trial retains the packed FP4 mask position. No change to VLIW,
scheduling, the cycle model, register boundaries or backpressure is needed.
The engine still accepts one issue per cycle and has two register stages.

The regular 16-lane sum uses 14 carry-save compressors in six layers,
reducing 16 operands to 11, 8, 6, 4, 3 and 2. Each compressor preserves
the sum modulo 2²⁹. Six leftover operands pass through unchanged. All
signed lane terms fit in 25 bits, so the exact 16-term result lies in
[−2²⁸, 2²⁸−16]. Only the final pair needs a carry-propagating add.
Bit 28 supplies the sign extension to 32 bits. Other lane counts keep
a 32-bit loop. Measurements and proofs below cover 16 lanes only.

## Measurements

[The follow-up on the same map](DOT_CSA_MEMORY.md) traces the other
FIFO launch and measures IMEM paths hidden by the global search.

HC-202609011030, WSL 2 Ubuntu 24.04, CPU 16 for Yosys 0.53+81,
OpenSTA 2.6.0 and tree checks, CPU 17 for engine verification. Each
flow used one logical CPU and one math thread with no GPU. All four
columns use the reduced one-superlane chip with FF storage, predictive
ASAP7 RVT libraries and the same 1200 ps SDC. Clocks are ideal and
wire RC is zero. B and F are previous measurements. CSA and CSA+FIFO
are new. B and CSA use the same automatic tree rules. F has nine
path-selected DOT pin changes plus a FIFO inverter bypass. CSA+FIFO
adds only a freshly selected FIFO bypass to CSA. Differences from B
include the signed alignment change and whole-chip remapping. They
cannot isolate the benefit of the compressors alone.

| Core setup | B | CSA | CSA+FIFO | F |
|---|---:|---:|---:|---:|
| TT WNS (ps) | −963.3474 | −777.6227 | −777.6227 | −943.3392 |
| SS WNS (ps) | −2066.3027 | −1715.8754 | −1715.8754 | −2025.0275 |
| TT failing | 11,822 | 12,484 | 11,696 | 11,161 |
| SS failing | 33,938 | 33,980 | 33,980 | 33,938 |
| TT negative sum (ps) | −910,203.5971 | −1,193,648.4953 | −712,538.6766 | −541,692.4848 |
| SS negative sum (ps) | −14,892,403.5949 | −15,356,976.4826 | −14,024,655.8549 | −13,652,729.4253 |

Both new worst paths start at `dot_act_scale_i[6]` and end on the D
pin driven by `tree_sum_comb[13]`. The new chip map reports 781,607
Yosys cells including 654 scope records, a mapped area of 103,353.33348
µm² before adding 45,151 buffers, and 87,177 timed core endpoints.
Yosys aliases three high sign copies, leaving 29 physical DOT sum
registers. The census accounts for 87,533 D pins and 754 outputs,
including 40 constants and eight Gray CDC entries. No missing endpoints
were excused. Avoid matching instance numbers across remaps.

On CSA, 11,515 TT failures share the FIFO bit-2 start. On this map
`_0732804_/A` is the inverter input. Moving it back from
`lpx_eco_n16691` to the raw QN net removes 788 global TT failures.
21,092 endpoints gain slack and none lose slack in each corner.
Both variants retain +42.3979/+62.6402 ps core hold, positive host
margins and zero reported slew, capacitance, recovery or removal failures.
Each corner checks 63,066 reset pins. Exact buffer collapse plus
Formality X-2025.06 covers 579,008 and 579,007 sink connections
respectively. These checks do not prove whole-chip RTL to gates.

## Functional and equivalence evidence

* VCS X-2025.06-SP1 compared 39,575 cycles against the frozen engine,
  including all 65,536 byte pairs per mode in eight modes, 512 packed
  and 4,096 mixed pairs, resets, invalid accumulations, saturation and
  4,464 X/Z cases. An independent E4M3 reference found zero mismatches
  in 262,144 vectors. The signed-left test passed 8,704 binary cases
  and 261,120 X/Z perturbations. The out-of-range shift by 17 produced
  the required SAT counterexample. The legal maximum is 16.
* Verilator 5.054 passed both raw CDC `-Wall` runs. The service self-test,
  chip commercial 7/7, program cluster 6/6, LPX DMA, cross-reference
  and LLM engines passed. The two injected faults were detected.
  The five suites total 16 PASS and two EXPECTED_FAIL. The historical
  [48 suites](REGRESSION_4AB2E8C.md) do not cover the new RTL.
* The first simulation launchers rejected stale trial digests before
  simulation. The patch pins the new candidate in both launchers.
  Reference RTL, test vectors, verdicts and scoreboards are unchanged.
* Production to C+ uses 19 local SAT obligations, one loop step and
  269 sum-cut Formality points. The new [proof](../synth/dc_fm_openroad/prove_dot_csa.py)
  binds both RTL files, checks the text outside the reduction, extracts
  the candidate compressor expressions and checks 21 SAT obligations
  using independent operands at each layer. The wrong carry shift
  produces a counterexample. This is a compositional two-state proof.
* Separately, DC X-2025.06-SP4 `compile_ultra` and native SVF produced
  a direct, uncut comparison of the new engine against its own gates.
  Register merging was disabled. Old operator-name priority hints were
  removed for this structure. Formality accepted 1,076/1,076 guidance
  entries, matched 281 inputs and proved 105 output and 164 DFF points,
  including all 32 stage-one sum bits. Zero failing, aborted, unmatched
  or unverified points. The example `class.db` run has negative setup
  and hold slack and 182 precompile LINT-1 warnings for unloaded cells.
  FM reported signedness and setup warnings. The direct equivalence
  result grants no physical or warning-clean qualification.

## Replay

Start with a fresh detached worktree containing these files, the project
EDA environment, an empty absolute output directory `OUT`, and one
available CPU in `OR_CPUS`. Keep the signed intermediate through its
composition check. The [measurement record](../synth/dc_fm_openroad/ppa_measured.json)
under `dot_csa_trial` includes digests, point counts and directed paths.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
export OR_CPUS OR_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1
export OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
git apply "$f/dot_signed_scale_trial.patch"
cp "$rtl" "$OUT/signed.sv"
bash "$f/prove_dot_stage.sh" "$OUT/stageL"
bash "$f/run_dot_rtl_lec.sh" "$OUT/cutL" --sum-cut
python3 -B "$f/check_dot_composition.py" "$OUT/stageL" "$OUT/cutL"
git apply "$f/dot_csa_trial.patch"
python3 -B "$f/prove_dot_csa.py" "$OUT/signed.sv" "$rtl" "$OUT/proof"
bash "$f/run_dot_signed_left.sh" "$OUT/leftCSA"
bash "$f/run_dot_preselect.sh" "$OUT/preCSA"
bash "$f/run_dot_e4m3.sh" "$OUT/e4"
bash "$f/run_step0.sh" "$OUT/step"
python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$OUT/cases" \
  prog_cluster lpx_mxfp8_dma high_intensity_cross_ref llm_accel_engines
GROQ_FM_VERIFY_LIMIT=0:05:00 bash "$f/run_dot_dc.sh" "$OUT/dcCSA"
python3 -B "$f/check_dot_dc.py" "$OUT/dcCSA"
```

Use the [chip B replay](CHIP_DOT_LOADS.md#replay) on this candidate
in a second fresh `OUT` directory. Stop after B, then generate the FIFO variant using the commands below.
Run the same groups, census, dual, buffer LEC and reset commands from
the B loop on its new netlist. Preserve the same original SDC.

```bash
mkdir "$OUT/csaF"
src="$OUT/chipB/trees/groq_lpu_chip_top_mapped.v"
bash "$f/run_row_grant_sta.sh" "$src" "$OUT/chipB/groups" "$OUT/rdCSA"
python3 -B "$f/chip_fifo_bypass.py" "$raw" "$src" "$OUT/rdCSA" "$OUT/csaF/trees"
```

Local records use `close_faffb61/csa` for the B-style measurement and
`close_faffb61/csaF` for the FIFO variant. No placement, routing,
parasitic extraction, hardware clock rate or signoff is implied.
