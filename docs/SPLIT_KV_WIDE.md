# Full-width Split-KV rescaling on the existing 144-bit ISA

The opt-in `wide_product=True` schedule keeps the VMUL product until
round-to-nearest-even. It runs on the existing single-stage VXM and
two-cycle MXM cluster configuration. No ISA, RTL or timing constraints
changed. [The previous default](REGRESSION_REPAIRS.md) still produces
the original binaries. The option changes numerical results, uses an
additional initialized zero row per chip and consumes more MXM issues.
Consumers must enable it on **both** passes to reproduce the trial.

## Measured two-pass result

Eight-chip VCS X-2025.06-SP1 runs on the fixed 32,768-token fixture,
with two 16,384-token programs, produced the following results.

| Quantity | Default | Wide product |
|---|---:|---:|
| First program cycles | 17,394 | 16,995 |
| Second program cycles | 17,504 | 17,099 |
| Sum of execution cycles | 34,898 | 34,094 |
| Maximum IMEM entries in each program | 786 / 844 | 738 / 790 |
| First program cosine | 0.619088 | 0.884865 |
| Merged cosine | 0.584197 | 0.792598 |

There are 127 inter-tile updates and six tree rescalings on the longest
chip schedule in each pass. The final merge adds two more rescalings.
Replacing 17 cycles with 14 saves 399 and 405 cycles respectively,
804 overall (2.304%). This excludes image loads and the host relay.
No operating frequency or measured power is inferred.

Both numerical schedules passed the nine short and four long VCS programs. The
[packed instruction checker](../compiler/test_longctx_wide.py) expanded
the two ICU loop slots and checked 4,832 rescalings across all 13 wide
programs. It checks stream direction, operand rows, zero preload and
alignment of VMUL, PRELOAD, EXEC, QUANT and return writes. A separate
arithmetic test covers all 256 signed inputs at each of five alpha codes.
The default regenerated 52 unchanged files across the same 13 programs,
including load data, instructions, expected readbacks and compile reports.

### Observed handoff

The [relay](../uvm_tb/vcs/llm_ultralong_32k/replay_handoff.py) reads
the actual first program words and stages them in chip 0 west bank 2
rows 18 and 19 of a new simulation. The wide run observed the following
128-bit words in simulator hex order.

| Program | Chip | Cycle | Data |
|---|---:|---:|---|
| First | 1 | 16,970 | `1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b` |
| First | 2 | 16,976 | `1f80fa96837f1f22cf3ab458859eff99` |
| Merged | 1 | 17,074 | `35353535353535353535353535353535` |
| Merged | 2 | 17,080 | `f3cbc708eb423bfd0a37cf0980b51bbd` |

Changing only the carried maximum to +127 triggered `PROG_DATA` on
chip 1 at cycle 17,074. Changing only the carried numerator to +127
preserved the first result. On chip 2 at 17,080 the simulation produced
`234b0a7d69426b2c625a351dfd265b31`, exactly the independently predicted
fault signature. Both controls also ran with the default schedule.
This verifies the dependence on the two imported words. Autonomous
state handoff remains open.

## Why the change works

With unchanged maximum the history coefficient is 4 in quarter units.
The old VMUL stream clips the product before division, so a history of
64 becomes 32. The default model counted 2,340 such lane clips during
local tile updates at unchanged maximum in pass zero and 2,077 in
pass one. The [compiler](../compiler/groq_longctx_compiler.py) now
offers a second sequence that reads the existing 32-bit result.

| Relative cycle | Operation |
|---:|---|
| 0, 1, 2 | Read alpha, history and an initialized zero vector. SXM aligns alpha at cycle 2. |
| 4 | VXM multiplies the two signed lanes. Its registered accumulator output keeps all product bits. |
| 5 | MXM west preloads that result. PRELOAD alone does not update the VXM snapshot. |
| 6 | Execute a zero dot with the resident K weights to produce the accumulator-valid event. |
| 9 | VXM selects the west accumulator and rounds right by two before INT8 saturation. |
| 12 | Write the rescaled vector to the requested west scratch row. |
| 14 | Next dependent operation can start. |

The earlier QK and PV accumulators are dead at each insertion site.
The extra zero row uses already allocated west bank 1 row 1. Executing
an extra zero dot can affect switching activity and telemetry. The
timing assumptions apply to this cluster configuration. Recheck the
cycle offsets before targeting a different VXM pipeline depth.

## Numerical limitations

[The independent error audit](../compiler/longctx_error_audit.py)
regenerates the exact seeded Q, K and V tensors. It compares each pair
of observations against its own integer tile, tree and pass model.
The FP64 online merge is checked against direct normalized attention
using the original score scale of 1/256. The measured cosine uses the
observed signed numerator and that normalized FP64 vector.

Diagnostics on this one fixture give 0.999818 after QK rounding,
0.919675 after adding the tile exponent LUT, 0.800996 after also using
the LUT for history and 0.812055 after quantizing history coefficients
to quarters. These intermediate figures depend on the order of the
software ablations. Only the two complete schedules have RTL evidence.
The hardware still lacks the softmax mass carried by the FP64 reference.
Multiplying a vector by one positive normalization factor alone leaves
its cosine unchanged. LUT error, rounding and saturated addition remain.
This synthetic fixture measures neither Qwen quality nor perplexity.

## Replay

Use the [WSL tool environment](WSL_RECOVERY.md) and a fresh absolute
directory in `run`. Set `OR_CPUS` to one free logical CPU.

```bash
set -euo pipefail
mkdir "$run"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
v=uvm_tb/vcs
s="$v/llm_ultralong_32k"
taskset -c "$OR_CPUS" python3 -B compiler/test_longctx_wide.py
taskset -c "$OR_CPUS" python3 -B compiler/test_longctx_error_audit.py -v
python3 -B "$s/test_handoff.py"
for mode in default wide; do
  opts=()
  if [[ $mode == wide ]]; then opts=(--wide-product); fi
  taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 --out "$run/$mode" "${opts[@]}" \
    llm_longctx_bench llm_ultralong_32k
  u="$run/$mode/llm_ultralong_32k"
  r="$run/relay_$mode"
  taskset -c "$OR_CPUS" python3 -B "$s/replay_handoff.py" "$u" "$r" --check-output
  taskset -c "$OR_CPUS" python3 -B compiler/longctx_error_audit.py "${opts[@]}" \
    "$u/03_prog_test_9953/sim.log" "$r/observed/sim.log" "$r/receipt.json" >"$run/$mode.json"
done
taskset -c "$OR_CPUS" python3 -B compiler/test_longctx_wide.py "$run"/wide/llm_*/flash_*
```

Add `--mxm-int8-only` to the VCS launcher for a second pass through
the wide schedule in a fresh directory. Use
`python3 -B uvm_tb/vcs/compare_cluster_runs.py attention DEFAULT_WIDE INT8_WIDE`
with the two VCS output directories. This checks the actual build
options and all 26 readbacks. In the first paired launcher the second
attention invocation lacked the INT8 define. That build is retained as
a default repeat in `int8/wide`. The comparator rejected it as an INT8
candidate. The accepted pair is `run2/wide` and `int8wide/wide`.
The `int8/projections` build carried the correct define.

WSL evidence is under `/home/ubuntu/groq_runs/recovery_e5565ee/qproj01`
on `HC-202609011030`. `run1` holds the wide run and `control1` holds
the fresh default control. Both ran on CPU 17. CPU 16 ran the final
attention pair in sequence. CPU 17 ran the registered INT8 projection
tests and the release checks. Each library used one thread. WSL wall time
moved backwards during one short unit test. Only testbench execution
cycles are used for comparisons.
