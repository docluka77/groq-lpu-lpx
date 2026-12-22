# Speculative sampler pipeline and multi-lane verification

## Interface contract

The chip-level default is `P_SPEC_PIPELINE=1`. A request accepted on rising
edge N retires on rising edge N+10. The interface accepts a request every
clock. Clients must use `spec_valid_o` to qualify the selected token, committed
tokens and KV advance. The CSR and PMU capture that result at the next edge.
A bubble keeps the last retired payload. Reset discards all inflight requests
and restores the RNG seed. Use `P_SPEC_PIPELINE=0` to retain the original
registered interface timing. The standalone `groq_spec_decode_tree_sampler`
remains the single-cycle oracle for differential simulation.

| Register stage | Sampling | Tree verification |
|---|---|---|
| 1–5 | Two bitonic layers each. Snapshot mode, thresholds, temperature and RNG on acceptance. | Verify local probabilities and extend valid paths to depth four. |
| 6–7 | Scaled positive logit differences, clamped weights, four prefix levels | Select using depth, probability and lowest-index tie break. |
| 8–10 | Nucleus mask and mass, integer target, first cumulative sum above target | Append the bonus token and align the result with the request. |
| 11 | Retire the selected mode, tokens, masks, KV advance and post-step RNG state together. | Same valid signal for all modes. |

## Reproduction on rgsver

Use a fresh checkout and the project's existing EDA environment. Set
`GROQ_SYN_ROOT` to the DC installation and `STORIES_MODEL` to the directory
with the two hash-checked Stories260K assets. Keep run directories outside Git.

```bash
export GROQ_SYN_ROOT="$(dirname "$(dirname "$(command -v dc_shell)")")"
bash synth/dc_fm_openroad/run_step0.sh "$GROQ_RUNS/step0"
bash synth/dc_fm_openroad/run_sampler.sh "$GROQ_RUNS/paired"
# Requires the prepared ASAP7 tree, PD_ROOT and the existing OpenROAD container.
OR_THREADS=1 bash synth/dc_fm_openroad/run_asap7_7nm_signoff.sh "$GROQ_RUNS/sampler_grt" sampler
```

`node02` ran Verilator 5.018 with raw `-Wall` for both CDC settings, VCS
X-2025.06-SP1 with UVM 1.2 for seeds 9501–9506 and the HTTP/SSE self-test.
All six UVM tests passed with zero UVM errors or fatals. The service generated
48 tokens in three requests with 12 SSE chunks. The suite used CPU 46,
one job and single-threaded numerical libraries. No GPU was requested.

Case 9504 checks that the result is neither early nor duplicated and exercises
the CSR update. Case 9506 broadcasts a value and then uses three one-hot DMA
masks. It checks all four corrected data words at slice 2, stream 0 after a
shared 144-bit instruction. The four-lane test covers the small behavioral
memory configuration. Physical SRAM arrays and multi-layer generation are
separate verification targets.

The droop controller uses the union of active slices and the smallest
combined skip count across lanes. Its scale remains normalized to one lane.
The zero-skip CSR still reads lane 0. Neither value measures full-die current.

## Standalone predictive ASAP7 results

The source hashes and measured values are in
[`sampler_standalone_asap7_grt`](../synth/dc_fm_openroad/ppa_measured.json).
The two serial runs on `node02` used CPU 50, one OpenROAD thread, Yosys
0.53+81 with slang, the project DFF map, ABC and OpenROAD
v2.0-17598-ga008522d8. The period was 1200 ps with 120 ps I/O delays,
a 5 fF output load and propagated clocks. Global routing estimated wire
parasitics. Power uses a uniform 0.15 activity factor and 0.5 duty cycle.

| Standalone sampler | Baseline | Pipelined |
|---|---:|---:|
| TT setup slack (ps) | −5598.2446 | +332.8329 |
| TT hold slack (ps) | +34.0373 | +14.4333 |
| SS setup slack (ps) | −8893.2256 | −95.2557 |
| SS hold slack (ps) | −0.1003 | −18.9789 |
| Design area (µm²) | 3138 | 4790 |
| Total wire length (µm) | 152681 | 194425 |
| TT vectorless power (mW) | 4.03734 | 15.39530 |
| Global routing overflow | 0/0/0 | 0/0/0 |

The worst SS setup path starts at the fifth sorter register and ends in
weight generation. The SS hold path starts at `logits_i[122]`. TT meets
the specified period for this block. SS setup and hold remain open.
These estimates do not establish full-chip closure, detailed routing DRC,
extracted STA, workload energy or signoff against a foundry PDK.
