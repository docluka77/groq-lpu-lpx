# Pipelined LPX top level on predictive ASAP7

The full `groq_lpu_chip_top` in run `chip02` completed placement, two-clock CTS
and global routing on rgsver (node02, 2026-12-23). **Timing and electrical
checks fail.** Global routing estimates wire RC. This run provides no detailed
route, extracted SPEF, foundry DRC/LVS, silicon measurements or chip-level LEC.

## Configuration and provenance

* The `fullchip` preset exercises all four LPX engines, the N+10 sampler,
  AXIS CDC and a pipelined VXM. One superlane, four banks, three address
  bits, eight instruction slots and INT8 MXMs are enabled. This small-memory
  configuration uses synthesized storage. The separate 16-macro memory
  result does not apply to this die.
* Yosys 0.53+81 with slang, the explicit ASAP7 DFF map and ABC produced
  776,452 cells. The completed mapping from `chip01` was reused byte for
  byte after correcting the container path to the tie-cell helper.
  Mapping SHA-256 is
  `1975ac60d7411ed60a25c69dd98a1f761bfb965e2dab32f5c55ecf77f55ff23b`.
  The physical run used OpenROAD v2.0-17598-ga008522d8, CPU 45, one thread,
  a 19 GiB container limit, no GPU and target utilization 0.45.
* The physical flow supplied 64,105 TIEHI and 51,476 TIELO cells before
  placement. The 494.1 × 494.1 µm floorplan has 128,130 µm² of reported
  design area after global routing. CTS covered all 78,145 core and 1,066
  host sinks with 12,689 and 197 inserted clock buffers respectively.
* The propagated core clock has a 1,200 ps period. The asynchronous AXIS
  host clock has a 2,400 ps period. The 148 AXIS inputs and tready now use
  240 ps host IO delays so the asynchronous clock groups leave them timed.
  Other timed IO uses 120 ps core delays. The external reset and scan-mode
  exceptions are unchanged. The timing check retains internal recovery
  and removal paths.

## Global routing and timing

OpenROAD routed 941,285 nets with 9,383,558 µm total wirelength and 0/0/0
overflow. TT vectorless power was 290.999 mW including 91.8564 µW leakage,
with 0.15 activity and 0.5 duty. The limits report lists 5,710 max slew
and seven max capacitance violations. Of 40 endpoints flagged by
`check_setup`, 37 D pins and three outputs connect directly to physical
tie cells in the written netlist. The checker records each unresolved name
if this tracing fails. The flow adds no exceptions to suppress these warnings.

| Corner | Path group | Worst max (ps) | Worst min (ps) |
|---|---|---:|---:|
| TT 0.70 V 25 °C | core | −3145.2529 | −503.5910 |
| TT | host_clk | +1234.7749 | +49.0496 |
| TT | asynchronous recovery / removal | −1959.6418 | +72.6769 |
| SS 0.63 V 100 °C | core | −4608.7925 | −729.3210 |
| SS | host_clk | +1010.9168 | +67.9536 |
| SS | asynchronous recovery / removal | −2860.3435 | +109.5145 |

The combined setup TNS was −149,897,008 ps. The nonpositive-slack search
returned 89,739 max and 2,902 min paths at TT, 113,896 max and 2,903 min
at SS. The search limit is 100,000 per path group, including asynchronous
checks. These are path counts and can exceed the number of flops.

Both corners' 100 worst max paths start at `_1409201_/QN`, the register
driving `csr_mbist_en` (CTRL bit 5). The worst path crosses halt and
instruction selection into the east MXM and ends at `_0985250_/D`.
The SS recovery failure starts at `_1405933_` in the internal reset path.
Of 100 worst SS min paths, 99 start at sampler tree inputs. The worst
runs from `spec_tree_parent_i[10]` to `_0799681_/D`.

The historical top at the same clock periods had core max slacks of
−5340.6694 ps TT and −8571.7646 ps SS. The critical path moved away from
the old logits logic. The host IO constraints and physical constant
drivers also changed, so this comparison cannot isolate the sampler effect.
[Standalone sampler closure](SAMPLER_PIPELINE.md) applies only to that block.

## Reproduction and acceptance

Use a new output directory with the site tool environment, prepared ASAP7
views and an allocated CPU. Set `OR_CPUS` to the allowed logical CPU.

```bash
flow=synth/dc_fm_openroad
out="$GROQ_RUNS/chip-new"
OR_THREADS=1 OR_CHIP_MEMORY=19g bash "$flow/run_asap7_7nm_signoff.sh" "$out" fullchip
chip="$out/chip_top_v2_lpx_7nm"
python3 -B "$flow/check_chip_grt.py" "$chip/openroad.log" "$chip/global.sdc"
```

The launcher records `metrics.json` and `timing.rc` in the chip directory.
A successful flow exit only means the tools finished. Gate code 2 records
open timing, coverage, routing or electrical checks. A missing or malformed
timing report is an error. Check `timing.rc` or invoke the checker directly
for a blocking gate. The measured run completed with flow code 0 and gate
code 2. The checker was replayed on the saved log, SDC, coverage, netlist
and limits report. The measured data live under `chip_asap7_grt_pipeline`
in [ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).
