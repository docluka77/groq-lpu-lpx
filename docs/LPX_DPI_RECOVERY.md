# LPX DOT, PCS and DMA verification

## Scope

The [later mode 5 audit](DOT_E4M3.md) found that this snapshot's
S1 sum tests missed the registered exponent error. The new tests check
the next output as well. This page records the earlier recovery runs.

The VCS suite [lpx_mxfp8_dma](../uvm_tb/vcs/lpx_mxfp8_dma)
runs the existing UVM sequence and three independent DPI scoreboards.
The new manifest uses the ordinary VCS launcher with seed 3611.
The old Verilator entry point remains separate. No chip RTL, timing
constraint, compiler instruction or pipeline length changes here.

On stock `a5fd3c1` RTL the positive run checked 3,600 cycles on each
of DOT, PCS and DMA, with zero mismatches. The test's own functional
covergroup reached 100%. This is a suite-local covergroup, with no
chip-wide code coverage claim. The injected run is required to fail
with precisely 3,505 DOT, 3,548 PCS and 2,036 DMA miscompares and the
scoreboard fatal. The checker counts the corresponding UVM messages,
compares them to the JSON report and rejects unrelated errors.
Independent PCS recovery seeds 8820, 8821 and 8822 also passed.

## Numeric corrections

The prior LPX DPI used an incorrect nonnegative shift for FP8 and
discarded all but four bits of the scale product in mode 5. For an
isolated E4M3 unit pair (`38 × 38`) or E5M2 unit pair (`3c × 3c`)
at neutral scale the old integer result was 8,192. Q10 gives 1,024.
For one E2M1 nibble pair `2 × 2` and `38 × 38` scales, mode 5 gives
4 instead of zero. Input encodings here are hexadecimal.

The DPI now decodes binary significands and exponents independently
in binary64. For an FP8 magnitude with fraction width f and bias b,
m is the normal hidden bit plus fraction/2^f, and e is max(E,1) − b.
The project computes floor(m₁m₂ × 2^(10 + min(12,e₁+e₂))) before
applying the sign. Mode 5 computes floor(S × m₁m₂) for the signed
Q2 sum S. Negative fractions round down. There is no left shift of
a negative signed C++ value. The exponent limit, fixed-point scales
and exception handling are project-specific. Test agreement cannot
establish equivalence with commercial microscaling arithmetic.

A separate integer oracle calls the actual DPI entry point, checks its
first-stage sum, valid and exception flag, and counts calls. It covered
65,536 ordered byte pairs each for E4M3 and E5M2. Each of eight signed
NVFP4 sums used all 65,536 ordered scale pairs. All 655,360 calls passed
under GCC 13.3 with the undefined behavior sanitizer enabled. This test
does not exhaust full vectors or the floating-point output conversion.

## Link recovery

The [PCS contract](pcs_and_switch_review.md) consumes a scrambler mask
on every scrambled DATA frame. At transaction 14 a bad CRC rejected
the payload. The prior DPI and sequence froze their masks, while the
receiver advanced. Transaction 15 was the first observed valid-bit
divergence. The DPI also now accepts a new TX frame only on handshake
and invalidates replay history during link training. The peer stimulus
advances on transmitted DATA even if the CRC is corrupt. Existing error
injections and comparisons remain enabled.

| Run | PCS mismatches | Reference CRC errors | Valid RX frames |
|---|---:|---:|---:|
| New DOT DPI, old link model and stimulus | 1,268 | 147 | n/a |
| Link model corrected, original stimulus | 0 | 1,229 | n/a |
| Link model and stimulus corrected | 0 | 147 | 3,166 |
| Repeat on unmodified parent RTL | 0 | 147 | 3,166 |

Runs one through three used an experimental DOT in a separate checkout.
The acceptance run used the unmodified DOT and chip sources at
`a5fd3c1`. The reports are retained in `dot01/uvm1`, `uvm2`, `uvm3`
and `stock1`, respectively. A misaligned stimulus can generate many
unintended CRC failures even when the scoreboard agrees. The new
regression checks both counts explicitly.

## Reproduction

Use [the WSL environment](WSL_RECOVERY.md), an absolute fresh
`run` directory and a free core in `OR_CPUS`. VCS X-2025.06-SP1 and
UVM 1.2 ran on WSL Ubuntu-24.04 host `HC-202609011030` with one worker
on CPU 16. An existing decode job used CPU 17. The map and small checks
shared the first affinity. Elapsed times are unsuitable for throughput
comparisons. No GPU was used.

```bash
set -euo pipefail
mkdir "$run"
v=uvm_tb/vcs
taskset -c "$OR_CPUS" g++ -std=c++17 -O2 -fsanitize=undefined \
  -fno-sanitize-recover=undefined -I"$VCS_HOME/include" \
  "$v/lpx_mxfp8_dma/test_dot_dpi.cpp" -o "$run/test_dot_dpi"
taskset -c "$OR_CPUS" "$run/test_dot_dpi"
taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 --out "$run/vcs" \
  lpx_mxfp8_dma pcs_recovery
```

Local evidence is under `/home/ubuntu/groq_runs/recovery_e5565ee`.
The [MEM snapshot](MEM_ADDRESS_PRESELECT.md) covered 28 of 43 suites.
The new LPX manifest brings the total to 44. Including LPX and the two
additional `memaddr01/decode5/turbo_replay` passes gives 30/44 suites,
87 passing cases, 18 expected failures and zero unexpected failures
on the same chip RTL. The three repeated PCS recovery cases count
once. The remaining 14 suites are outside this snapshot.
