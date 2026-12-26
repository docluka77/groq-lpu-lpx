# WSL recovery and regression evidence

## Engineering branch at e5565ee

The 2026-12-26 UTC replay on `HC-202609011030` used Ubuntu 24.04 under
WSL 2. The two subsequent documentation commits through `ec65957` have
the same RTL, tests, compiler and synthesis scripts. The local run root
was `~/groq_runs/recovery_e5565ee`. The earlier Windows and WSL working
trees had pending files and were left intact. See
[`wsl_recovery_e5565ee`](../synth/dc_fm_openroad/ppa_measured.json)
for input hashes and scope.

| Check | Result | Local log under the run root |
|---|---|---|
| Verilator 5.054, unfiltered `-Wall` | AXIS CDC off and on passed | `baseline/chip/lint{0,1}.log` |
| VCS X-2025.06-SP1, UVM 1.2 | Chip seeds 9501–9506 passed with zero UVM errors and fatals | `baseline/chip/vcs.log` |
| Stories260K service | Self-test passed, 12 SSE chunks and reset recovery | `baseline/chip/server.json` |
| Eight-chip programmable cluster | 6/6 default and 6/6 INT8. 21 identical program/input/readback hashes. Full layer 569 cycles, three readbacks | `baseline_v2/summary.log` |
| MXM RTL vs 6616bd0 and integer model | 12,288 edges, 4,186 issues, 1,445 adjacent pairs, 521 collisions, 18 resets | `baseline_v2/retime/` |
| CSR BMC and ICU assertions | Bitwuzla 20 steps and Yosys 8 steps passed | `p0formal/{csr,icu}.log` |
| ICU and MXM column equivalence | 2,482 ICU points and the column capture SAT check passed | `p0formal/proof/` |
| DC X-2025.06-SP4 and Formality X-2025.06 | CSR, ICU, multiplier, INT8 column and slice passed. 14,228 points across scopes | `p0lec.log` |
| Python architecture model | 22/22 tests. Tests 19–22 consume checked-in calibration or telemetry records | `golden02/golden.log` |

The DC checks use `class.db` and include proven module boundaries. They
establish block equivalence only. The model tests did not measure energy
or repeat the historical calibration. The cluster uses Stories260K with a
four-token attention case. No new Qwen or complete 44-suite run is implied.

The first cluster preparation failed on missing PyTorch. The first isolated
golden-model copy omitted the benchmark records. Replay used the existing
PyTorch environment and restored the original benchmark inputs. The initial
logs remain under `baseline/summary.log` and `golden/golden.log`.

### Environment and replay

Use an existing licensed shell and absolute paths for the site installations.
Run on one available logical CPU per command. The recorded jobs used 6 and
7, at most two pinned jobs at once, one VCS job and one thread per numerical
library. The machine had 20 logical CPUs and 15 GiB RAM. Other local work ran
concurrently. CUDA was disabled for these checks. The VCS launcher warned
about the WSL kernel version. No tool installation or license was changed.

```bash
set -euo pipefail
export GROQ_RUNS="${GROQ_RUNS:-$HOME/groq_runs}"
export STORIES_MODEL="${STORIES_MODEL:-$GROQ_RUNS/models/stories260k}"
export GROQ_SYN_ROOT="${GROQ_SYN_ROOT:-$SYNOPSYS}"
export OR_CPUS="${OR_CPUS:-$(python3 -c 'import os; print(min(os.sched_getaffinity(0)))')}"
export MAKEFLAGS=-j1 CUDA_VISIBLE_DEVICES="" PYTHONDONTWRITEBYTECODE=1
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
# Site-specific Python environment and the oss-cad-suite bin directory.
export PATH="$PYTORCH_VENV/bin:$PATH:$OSS_CAD_BIN"
export PYTHONPATH="$GROQ_RUNS/py312${PYTHONPATH:+:$PYTHONPATH}"
run=$(mktemp -d "$GROQ_RUNS/checkpoint.XXXXXXXX")
export TMPDIR="$run/tmp" XDG_CACHE_HOME="$run/cache" TORCH_HOME="$run/torch"
mkdir "$TMPDIR" "$XDG_CACHE_HOME" "$TORCH_HOME"
taskset -pc "$OR_CPUS" $$
python3 -B -c 'import torch,numpy,sentencepiece; print(torch.__version__,numpy.__version__,sentencepiece.__version__)'
flow=synth/dc_fm_openroad
bash "$flow/run_step0.sh" "$run/chip"
python3 -B uvm_tb/vcs/run.py --out "$run/int8" --jobs 1 --mxm-int8-only prog_cluster
python3 -B uvm_tb/vcs/run.py --out "$run/orig" --jobs 1 prog_cluster
python3 -B "$flow/check_mxm_programs.py" "$run/orig/prog_cluster" "$run/int8/prog_cluster" >"$run/programs.json"
bash "$flow/run_mxm_retime.sh" "$run/retime"
sby -d "$run/csr" formal/csr_ctrl/proof.sby
yosys -s formal/prove_icu_slice.ys >"$run/icu.log"
bash "$flow/prove_mxm_ctrl.sh" "$run/proof"
bash "$flow/run_mxm_ctrl_lec.sh" "$run/lec"
git archive HEAD arch_model benchmarks | tar -xmf - -C "$run"
(cd "$run" && python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v)
```

On this host the Python environment was `~/.venvs/pytorch-cu132`. NumPy
and SentencePiece came from `$GROQ_RUNS/py312`. Yosys 0.53+81 with slang,
SBY v0.53-1-gb47d282 and Bitwuzla 1.0-prerelease came from an existing
OSS CAD Suite. The native OpenROAD binary reported v2.0-17598-ga008522d8.
No `verdi`, `lc_shell`, `pt_shell`, `StarRC`, `spyglass` or `vc_static` was
found on this shell's PATH. The bundled ICC2 and FC launchers stopped at
a missing `libsasl2.so.3`. These results do not establish commercial
physical signoff capability.

## Earlier recovery from dc648c2

The source was checked against `dc648c242fb09e8d98d6cbf545756e1aea7a25d0` on
`rgsver/uvm-regression`. The baseline contained 42 SystemVerilog files and 14,437
lines under `rtl/` and `sram_ip/`. Use a Linux checkout and a fresh output directory.

```bash
# Enter the existing licensed tool environment before running these commands.
export GROQ_RUNS="$HOME/groq_runs"
export STORIES_MODEL="$GROQ_RUNS/models/stories260k"
export GROQ_SYN_ROOT="$SYNOPSYS"  # DC root, before invoking fm_shell
bash synth/dc_fm_openroad/run_step0.sh
GROQ_DC_FM_ONLY=1 bash synth/dc_fm_openroad/run_commercial_v2_signoff.sh "$GROQ_RUNS/logic-v2"
```

The first command requires Python with NumPy and SentencePiece, Verilator, VCS
with UVM 1.2, and the two files `stories260K.bin` and `tok512.model` matching
`uvm_tb/vcs/stories_head/vectors.py`. Each run records the asset hashes and
checkout status. The second command runs the seven DC and Formality jobs
without starting the Docker/OpenROAD phase. Use a fresh directory for each run.

The shell entry points accept an optional `GROQ_ENV_SH` site setup file.
`GROQ_RUNS` defaults to `$HOME/groq_runs`. Set `GROQ_MODELS_DIR` for Qwen,
`ASAP7_PDK` for the prepared ASAP7 tree, `PD_ROOT` for the physical platform,
and `VIEWS` and `CORNERS` for the SG13 Liberty views. The prepared ASAP7 tree
needs the unpacked and combined Liberty files used by the Yosys/ABC flow.
`OR_CPUS` defaults to the first two CPUs allowed by the current process affinity.
The repository root comes from the location of the calling scripts. Formality
can change `SYNOPSYS` during startup, so the shell captures the DC library root
before launching it. The combined flows still require site-provided dependencies.

## Local evidence

Host `HC-202609011030`, WSL 2 Ubuntu 24.04.5, 20 logical CPUs, 15 GiB RAM.
The recovery script ran on CPUs 0 and 1 with one simulation job and one thread
per numerical library. No GPU was used.

| Check | Observed result |
|---|---|
| Verilator 5.054, raw `--lint-only -Wall` | The baseline README list passed CDC off and reported SYNCASYNCNET with CDC on. Separating the output stage and naming the HeadReduce parameter guard allowed the wider UVM source list to pass both settings. |
| VCS X-2025.06-SP1, UVM 1.2 | Seeds 9501–9505 passed at baseline and after the changes. Zero UVM errors and fatals in the rerun. The compiler log contains a WSL kernel warning and a shell redirection diagnostic. |
| Python 3.12.3, NumPy 1.26.4, SentencePiece 0.2.1 | Stories260K service self-test passed with 3 requests, 48 generated tokens and 12 SSE chunks, including soft reset. This exercises the software service. |
| DC X-2025.06-SP4, Formality X-2025.06 | Default reset synchronizer compiled to class.db with SVF. Both the revised RTL with SVF and the original RTL without SVF matched that netlist, 3/3 points each. |
| Library Compiler | No standalone lc_shell found. DC topographical mode started. Actual read_lib tests on and_or.lib, official ASAP7 RVT SEQ TT/SS/FF and fakeram7_2048x39.lib all returned LCSH-3. No ASAP7 DB generated. |
| Physical tools | Embedded icc2_shell and fc_shell both failed to load libsasl2.so.3. No runnable pt_shell, StarRC, standalone Verdi, vc_static, SpyGlass or TetraMAX found. DC exposes insert_dft and dft_drc. Scan insertion and ATPG need separate validation. |
| Open tools | Yosys 0.33 ran with its private Tcl library. The slang plugin was absent. No sby or openroad on PATH. |

The local v2 logic-only run on CPUs 2 and 3 returned `Verification SUCCEEDED`
for all seven jobs. Formality reported 3 passing points for reset, 1198 for the
FIFO, 1426 for AXIS, 1216 for CSR, 1008 for FWHT and 785 for KV. The legacy
sampler passed 256 sorter points, 24 multiplier points and 1592 parent points.
The parent report also lists two reference-only registers for bit zero of
`accepted_node_mask_o` and `nucleus_mask_o`, both constant one after reset.
Preserve this distinction when comparing against older unmatched-point totals.

The local Liberty probe used the ORFS ASAP7 platform from
`4d6cab2e7afe6b3eeb96b0dc625e405772aa4a92`. The standard cell time unit is
1 ps while the SRAM Liberty uses 1 ns. Only a nominal SRAM view was present.

## Scope of the historical physical results

The ASAP7 values in `synth/dc_fm_openroad/ppa_measured.json` are historical
predictive-PDK measurements. The recorded full-chip configuration uses one
superlane, four banks, three address bits, IMEM depth eight and disabled MXM
FP8/FP16. It is separate from the 16-macro SRAM experiment. At a 1200 ps core
period the recorded TT sampler slack was −5340.67 ps. The emergency throttle
endpoint had +119.08 ps TT and −220.89 ps SS. Zero global routing overflow
does not establish setup/hold closure, detail-route DRC, extracted timing or
foundry signoff. Re-run physical implementation after RTL changes before
attributing any of those measurements to a new revision.
