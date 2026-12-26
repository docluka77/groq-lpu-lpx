# DOT mode 5 subnormal scales

Two scale bytes `01/38` and two streams of 32 E2M1 nibbles `7` exposed
a factor-of-two error. Each unscaled term represents 6 × 6. The true
scaled sum is 2.25, so the project's four-times output is 9. The old
RTL returned 4 on the integer port and 4.5 on the floating port.
Both DPI implementations originally repeated the exponent error.

## Numeric contract

The [OCP OFP8 specification, p. 12](https://www.opencompute.org/documents/ocp-8-bit-floating-point-specification-ofp8-revision-1-0-2023-12-01-pdf-1/)
assigns a nonzero E4M3 subnormal exponent −6 with no hidden leading
one. The scale magnitude for fraction F is F/512. For a finite normal
with field E the magnitude is (1 + F/8) × 2^(E−7). The RTL now captures
the E8-biased exponent as 120 + max(E, 1) on **both** scale inputs.
For codes with zero magnitude the significand already forces zero.
Inputs with bit 7 set remain magnitude aliases on this interface.

The [NVIDIA NVFP4 description](https://docs.nvidia.com/deeplearning/transformer-engine/features/low_precision_training/nvfp4/nvfp4.html)
uses an E4M3 scale per 16 elements and a global FP32 scale per tensor.
This implementation consumes one pair of scales for the entire 32-term
DOT. It lacks a separate global scale input. Full format compatibility
and a match to a proprietary Groq datapath remain unverified.

For mode 5 the engine multiplies two twice-magnitude E2M1 integers per
lane with the product sign. Let S be their signed sum, and m be F for
E=0 or 8+F otherwise. The first stage stores floor(S × mA × mB / 64).
The second stage applies the combined exponent. The integer magnitude
shift is clamped to ±7 and right shifts truncate toward zero. Floating
output uses the full exponent. Scale codes 7f and ff set the exception
flag and force canonical FP32 qNaN, even when the peer is zero. The
integer result still follows the project's arithmetic. Two register
stages, II=1, accumulator behavior, invalid cycles and APB timing remain
unchanged. The separate DOT port does not add a 144-bit instruction.

[OCP MX Table 7](https://www.opencompute.org/documents/ocp-microscaling-formats-mx-v1-0-spec-final-pdf/)
assigns E8M0 code 00 the exponent −127. E8M0 has no encoded zero.
This project's use of that byte as a skip sentinel in other modes
is a separate compatibility gap. The Python architecture model has
different NaN handling and a wider signed right shift. It provides
limited cross-checks for this change.

## Paired raw-port results

VCS X-2025.06-SP1 ran on HC-202609011030 under WSL Ubuntu 24.04.
The same testbench and Python checker enumerated all 65,536 ordered
scale-byte pairs for each unscaled signed sum +4608, −4608, +1 and −1.
The first two sums avoid stage-one rounding. The single active term in
the other two exercises floor rounding on either side of zero. The
checker reconstructs scale magnitudes using exact binary fractions.
It compares the next registered result even across stream boundaries.
Accumulation and clear are disabled for this sweep.

| Port or group | Original mismatches | Corrected mismatches |
|---|---:|---:|
| Any checked output | 22,428 | 0 |
| FP32 | 22,236 | 0 |
| Unaccumulated INT32 | 9,856 | 0 |
| Accumulator in bypass | 9,856 | 0 |
| Exception, skip and zero count | 0 | 0 |
| Pairs without any nonzero subnormal | 0 | 0 |

Rows overlap. The first column records actual failures against the
same acceptance condition. No unrestricted equivalence to the old RTL
is expected. The older [preselection trials](DOT_PRESELECT.md) use
the old numeric contract. Run those in a detached checkout of
`b7ebf9665c8937d0a3adac16570be2f9ce18ed1b`.

| SHA-256 | Original | Corrected |
|---|---|---|
| DOT RTL | `a5b16679f75cb836fa6fa4a593533fa899a23257d51fc1b285c8e62f33b9de56` | `4d5d6e52da8e8654d2c21d087268a963cfe906a709ed4466699452850464dcee` |
| Captured trace | `4228ed905f734bd8d57889b9c910634d4a85a0f2ed7c69e1ac60850a640e73c8` | `9518271b71a5bbb32205a6f1670ec466fa2241de64853681699c43147654c1be` |

## Other verification

* Each C++17 reference passed 655,360 calls under GCC 13.3 with UBSan.
  Each checked both registered scale exponents and 524,288 next-cycle
  mode 5 results for eight signed sums. The last result drains on the
  first mode 1 input. The architecture suite passed 22 tests.
* Yosys 0.53+81 with slang proved two-state assertions for the sampled
  S1 scale registers and, separately, validity, flags, zero counts and
  zero/NaN results at the outputs. The first check observes the second
  SAT frame. The output checks observe the third frame. Initial state
  and sampled inputs are unconstrained. Two reset-started traces cover
  opposite mode 0 / mode 5 transitions. Reinstating the wrong exponent
  produced a counterexample for 01/38. These are bounded checks.
  The in-RTL mode guard for the S1 NaN property also moved to the S1
  mode delay. The port proofs use their own history registers.
* Verilator 5.054 passed raw `-Wall` with AXI CDC off and on. VCS passed
  seven chip cases including the original 64-cycle schedule in 9507.
  That case also checked five pairs (01/38, 38/07 with negative data,
  04/04, 08/38, 00/38) on the live ports and then read five APB snapshots
  after clearing the streams. The software service self-test passed.
* Both program-cluster variants passed 6/6. The LPX and high-intensity
  suites passed 10,800 and 300,000 positive checks respectively. Both
  injections failed as expected. The LLM-engine case passed. That case
  uses normal or zero scales and provides regression coverage only.

These are focused checks on the corrected source. Earlier full-suite
coverage counts and physical measurements belong to their named snapshots.
The local run root is `/home/ubuntu/groq_runs/recovery_e5565ee/dot01`.
Directories `oldscale1`, `newscale1`, `scale_dpi1`, `scale_sat1`, `stepS`,
`uvmS` and `progS` contain the logs. The arithmetic tests used logical
CPU 17. The chip and UVM runs used CPU 16 with a single job at a time.

See the [corrected timing results](DOT_SCALE_TIMING.md) for the new chip map.

## Reproduction

Use a configured EDA shell from the repository root. Set OUT to a fresh
absolute directory, OR_CPUS to one allowed CPU and STORIES_MODEL to
the directory holding the Step 0 assets. To reproduce the initial
failure, replace just the DOT RTL in a disposable checkout with the
version at b7ebf96 and run the raw-port regression in its own directory.
It returns nonzero and preserves `report.json` and `ports.tsv`.

```bash
set -euo pipefail
: "${OUT:?fresh output}" "${OR_CPUS:?one CPU}" "${VCS_HOME:?VCS installation}"
mkdir "$OUT" "$OUT/tmp"
export TMPDIR="$OUT/tmp" TMP="$OUT/tmp" TEMP="$OUT/tmp"
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
f=synth/dc_fm_openroad
v=uvm_tb/vcs
bash "$f/run_dot_e4m3.sh" "$OUT/ports"
bash "$f/prove_dot_status.sh" "$OUT/proof"
for ref in lpx hix; do
  flags=()
  if [[ "$ref" == hix ]]; then flags+=(-DDOT_DPI_HIX); fi
  taskset -c "$OR_CPUS" g++ -std=c++17 -O2 -fsanitize=undefined \
    -fno-sanitize-recover=undefined -I"$VCS_HOME/include" "${flags[@]}" \
    "$v/lpx_mxfp8_dma/test_dot_dpi.cpp" -o "$OUT/$ref"
  taskset -c "$OR_CPUS" "$OUT/$ref"
done
taskset -c "$OR_CPUS" python3 -B arch_model/test_golden_model.py
bash "$f/run_step0.sh" "$OUT/chip"
taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 --out "$OUT/uvm" \
  lpx_mxfp8_dma high_intensity_cross_ref llm_accel_engines prog_cluster
taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 --mxm-int8-only \
  --out "$OUT/int8" prog_cluster
```
