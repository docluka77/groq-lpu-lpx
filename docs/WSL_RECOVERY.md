# WSL recovery from dc648c2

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
