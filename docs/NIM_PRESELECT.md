# NIM operand preselection

The [KV chip map](KV_CHIP_TIMING.md) at `d28a409` put the ICU issue
decision in front of the NIM stream mux, signed byte addition and TX CRC.
The longest directed path through the ICU enable reached CRC bit 2 at
both corners. This experiment moves selection earlier without adding an
issue cycle. The 144-bit instruction, two-cycle MXM schedule, scoreboard
and compiler remain unchanged.

## RTL behavior

- In `groq_lpu_top`, SID bits 111–107, chip destination bits 19–16 and
  route control bits 21–20 come straight from the NIM instruction.
  The existing valid check still controls issue. The opcode at bits
  119–116 retains its issue mask. Forwarding affects RX admission even
  when the local stream is idle.
- In `groq_nim_realsync`, a matching buffered flit wins. Otherwise the
  current RX payload is the remote operand for AllReduce. The due-now
  bypass also uses that same payload, so only retirement and queue
  control need to wait for its eligibility check. Direct and buffered
  receives, slot reuse, CRC errors and the collision indication keep
  their original priorities.
- The initial raw-opcode experiment differed from the frozen reference
  at cycle 183 in `vcs2`. The revised implementation restores the
  masked opcode. The test retains the four-state check.

## Evidence

All new runs used Ubuntu 24.04 under WSL 2 on `HC-202609011030`, in
`/home/ubuntu/groq_runs/recovery_e5565ee/nim01`. Each heavy job used
one pinned logical CPU, 16 or 17, with at most two concurrent jobs.
The two LPU copies use the full parent SHA in the runner. Before
elaboration the runner compares the other LPU sources byte for byte.

| Check | Observed result | Archive |
|---|---|---|
| VCS X-2025.06-SP1, direct LPU differential | 238 cycles each for VXM pipeline and PC row parameters 0/0 and 1/1 | `vcs4`, `vcs5` |
| Formality X-2025.06, old and new LPU RTL | 100,681 passing points by name, 34,721 ports and 65,960 DFFs. Zero unmatched compare points | `oldnew2` |
| NIM RTL to DC X-2025.06-SP4 with class.db and native SVF | 1,209 passing, zero unmatched compare points | `lec2dc` |
| NIM RTL to Yosys 0.53+81 ASAP7 mapping | 1,209 passing, zero unmatched compare points | `lec3asap7` |
| NIM assertions under Yosys SAT | 13 assertions over six steps with zero initial state, 78 imports | `nimformal1` |
| NIM retirement, VXM/NIM and C2C pins | 10 positive passes and 3 expected failures | `reg1` |
| Verilator 5.054, VCS and software | Raw -Wall with CDC off/on, 6 chip, 6 default cluster, 6 INT8 cluster per memory binding and Stories260K self-test passed | `chip1`, `verify1_*` |
| KV ingress and DMA with power transitions | 12 cases passed across 1/2/4 superlanes and both memory bindings | `duali*`, `duala*` |

Both differential tests sweep 32 SIDs and 64 route inputs separately.
Each checks 95 SEND, 16 LOOPBACK, 20 AllReduce ADD and 16 FORWARD
events, 147 total transmissions, plus nine blocked cases. The independent
scoreboard checks the serial CRC, route, saturating byte result, stream
reinjection, early arrival and a collision between two due releases.
The collision must report the error, use the older data and clear the
error without a duplicate output. The test also exercises X/Z values.
The four cluster runs use the same 21 program and data files as the
preceding reference. The layer check still takes 569 cycles.

The LPU RTL comparison uses `P_MEM_ADDR_W=3`, INT8-only MXM,
`P_VXM_PIPE_STAGE=1` and `P_PC_ROW=1`. Formality classified 4,148
constant registers and 56 unread points outside the passing count.
The first 250 s timeout occurred during model construction. The
successful run took 7 min 32 s. This comparison excludes the SoC
wrapper, DMA and chip pins. The two block LEC runs cover the NIM alone.
The bounded assertions give no unbounded guarantee.

### Recovering register correspondence

The first ASAP7 run left 525 unmatched compare points on each side and
reported 20 failing points at its limit. The first manual match attempt
targeted the library instance and failed with FM-073. The final script
resolves the internal `q_int_reg` under each DFF instance. It maps the
512 deskew payload bits, 64 time bits and four valid bits using the
pre-techmap Q drivers and the retained RTLIL identifiers. Two Verilog
exports of the mapped design must agree on gate type, pin order and a
one-to-one renaming of pin nets. The ascending unpacked slot dimension
and descending packed valid vector have opposite indexing conventions.

The 580 hints specify only corresponding registers. No input, internal
value or black-box assumption was added. Formality matched another 324
points by name and 305 by signature. All 885 DFFs and 324 output ports
passed. The three mapped Verilog files are byte-identical with SHA-256
`ed23601c3feedff75847dc84ada56de1c0b3e731267b5324f5f694c1c933ba65`.
The two earlier diagnostics remain in `lec1asap7` and `lec2asap7`.

## Additional regression

The first 17-suite expansion in `more1` reported 42 passes, 9 expected
failures and 5 failures. Four short-context programs read beyond loaded
KV rows. The high-intensity positive case reported 39,458 DOT and
37,500 KV quantization mismatches, with zero NIM mismatches. The parent
`d28a409` reproduced those exact counts in `hix01/before1`.
The negative case also contained the same unintended arithmetic errors.
These findings require separate compiler and reference-model fixes.
The passing NIM checks above do not include the failed cases.

[The follow-up regression](REGRESSION_REPAIRS.md) reproduces and
resolves all five failures on the same chip RTL. The original failure
logs are retained.

## Replay

Use a fresh absolute output path and a configured [Linux tool shell](WSL_RECOVERY.md).
Run from the checkout with the parent commit in local history and choose
an available logical CPU in `OR_CPUS`.

```bash
f=synth/dc_fm_openroad
mkdir "$run"
bash "$f/run_nim_preselect.sh" "$run/rtl" vcs
bash "$f/run_nim_preselect.sh" "$run/rtl_pipe" vcs-pipe
bash "$f/run_nim_preselect.sh" "$run/lpu_fm" fm
bash "$f/run_mxm_ctrl_lec.sh" "$run/dc" groq_nim_realsync
bash "$f/run_mxm_ctrl_asap7_lec.sh" "$run/asap7" groq_nim_realsync
taskset -c "$OR_CPUS" yosys -m slang -s formal/prove_nim_realsync.ys >"$run/formal.log"
python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$run/reg" nim_retirement vxm_nim groq_c2c_pins
bash "$f/run_step0.sh" "$run/chip"
(cd "$f" && python3 -B -m unittest -v test_nim_fm_pairs test_chip_io test_chip_trees)
```

The [KV checks](KV_INGRESS.md#replay) and
[cluster replay](MXM_CTRL_RETIME.md#replay) describe the larger regressions.

## Chip timing after NIM preselection

The `426ed1b` map and [the previous map](KV_CHIP_TIMING.md) use the
same 1,200 ps constraints, one Superlane, reduced FF storage and a
buffer insertion threshold of 20. All 753 core output constraints are
preserved. This is a directed OpenSTA 2.6.0 comparison on predictive
ASAP7 with ideal clocks, before placement and wire RC.

| Setup scope | TT before (ps) | TT after (ps) | SS before (ps) | SS after (ps) |
|---|---:|---:|---:|---:|
| Effective ICU enable | −141.3165 | −93.7944 | −834.7498 | −740.9033 |
| MBIST enable | +230.0598 | +227.4186 | −258.9829 | −262.9944 |
| APB telemetry | +203.3248 | +203.3248 | −244.2629 | −244.2629 |
| Product inputs | +50.2978 | +49.1390 | −536.6497 | −538.0881 |
| Reduction | −102.9704 | −91.3909 | −782.4235 | −766.6353 |
| Row inputs | +342.6652 | +381.5783 | −106.5930 | −30.0324 |

Reachability from the effective ICU enable into NIM stream data fell
from 128 bits to zero. All eight TX CRC bits remain reachable through
control. The slowest SS path through that enable now ends in west MEM.
Arrival is 1,398.3960 ps at bank 2 address bit 0 and 1,911.1028 ps at
the D pin after the March and repair logic. Even ideal downstream logic
would leave late address generation. This needs a separate fix.

SS row violations fell from 40 to 17 of 64. Product input violations
remained at 6,157 of 8,192, with TNS −1,881,641.0399 ps. Both KV
handshake outputs met max and min constraints at both corners. All
61,162 core reset pins passed recovery and removal at both corners.
These scoped checks give no routed chip WNS or signoff result.

Yosys 0.53+81 reported 785,219 objects including 654 scope entries,
784,565 emitted cells and 103,743.3193 µm² before explicit ties.
The tree pass added 19,051 buffers. Structural reversal recovered
the original netlist hash. Formality checked the tree cut with 1,528
inputs and 247,838 outputs. This leaves full-chip RTL-to-gate LEC open.

The WSL run directory is `nim01` under the original recovery root.
CPU 17 ran the map in 17 min 23 s with a peak of 4,671,016 KiB.
The [map replay](KV_CHIP_TIMING.md#provenance-and-replay) uses the new RTL with
`kv01/rawD/map.sdc` for both STA runs. The artifacts are `mapE`,
`rawES`, `treesET`, `proofET`, `dualET`, `pairedET.json` and
`coneE1/report.json`. The previous reachability report is `coneD1/report.json`.
