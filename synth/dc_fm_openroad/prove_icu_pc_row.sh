#!/usr/bin/env bash
# Two-state, edge-sampled induction. async2sync models reset assertion and
# release at the sampled boundaries, not analog reset timing or glitches.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh ICU row proof directory}")
mkdir "$out"
cd "$REPO"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
cat >"$out/proof.ys" <<'YS'
read_slang --no-implicit-memories --single-unit -DSYNTHESIS --top icu_pc_row_check -Irtl rtl/groq_pkg.sv rtl/groq_icu_slice.sv formal/icu_pc_row_check.sv
prep -top icu_pc_row_check -flatten
memory_map
async2sync
opt -full
techmap
opt -full
check -assert

# Reset from arbitrary initial contents, both asserted and just released.
sat -verify -seq 1 -set rst_n 0 -prove bad_reset 0 -prove bad_row 0 -show pc -show rows
sat -verify -seq 2 -set-at 1 rst_n 0 -set-at 2 rst_n 1 -prove-skip 1 -prove bad_reset 0 -prove bad_row 0 -show pc -show rows
# The only induction hypothesis is the output invariant itself. No state
# initialization, opcode restrictions, enable constraints or reset exclusions.
sat -verify -seq 2 -set-at 1 bad_row 0 -prove-skip 1 -prove bad_row 0 -show rst_n -show pc -show rows

# Separate existence checks. Require reset release and actual PC motion.
sat -seq 5 -set-at 1 rst_n 0 -set-at 2 rst_n 1 -set-at 3 rst_n 1 -set-at 4 rst_n 1 -set-at 5 rst_n 1 -set-at 3 all_rows 1 -set-at 4 outside 1 -set-at 5 wrapped 1 -show pc -show rows -show rst_n
sat -seq 4 -set-at 1 rst_n 0 -set-at 2 rst_n 1 -set-at 3 rst_n 1 -set-at 4 rst_n 1 -set-at 2 entering 1 -set-at 3 releasing 1 -set-at 4 advanced 1 -show pc -show rows -show rst_n -show icu_enable_i -show slice_notify_ready_i
YS
sha256sum rtl/{groq_pkg,groq_icu_slice}.sv formal/icu_pc_row_check.sv \
    synth/dc_fm_openroad/prove_icu_pc_row.sh "$out/proof.ys" >"$out/inputs.sha256"
{
    hostname
    date -u
    echo "PID $$ CPUs $OR_CPUS"
    yosys -V
} >"$out/host.log"
taskset -c "$OR_CPUS" yosys -m slang -s "$out/proof.ys" >"$out/proof.log" 2>&1
test "$(grep -c '^SAT proof finished - no model found: SUCCESS' "$out/proof.log")" = 3
test "$(grep -c '^SAT solving finished - model found:' "$out/proof.log")" = 2
sha256sum --quiet -c "$out/inputs.sha256"
echo 'ICU_PC_ROW_PASS slices=8 bits=16 rows=8 reset=2 induction=1 witnesses=2' | tee "$out/result"
