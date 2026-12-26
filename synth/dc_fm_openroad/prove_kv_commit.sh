#!/usr/bin/env bash
# Safety by induction at the deployment width. Additional bounded state and port
# check and explicit reachable traces on a three-bit payload instance.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh KV commit proof directory}")
width=${KV_WIDTH:-140}
[[ $width =~ ^[1-9][0-9]*$ ]] || { echo "Invalid KV_WIDTH: $width" >&2; exit 2; }
mkdir "$out"
mkdir "$out/tmp"
cd "$REPO"
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1

# async2sync models sampled asynchronous reset. This does not test analog
# reset timing, inter-edge glitches, or X/Z behavior. Keep storage and state
# unconstrained at startup. The first sampled reset establishes the invariant.
prepare_model() {
    cat <<YS
read_slang --single-unit --no-implicit-memories -DSYNTHESIS -Irtl --top kv_commit_check -G P_WIDTH=$1 rtl/groq_kv_commit.sv formal/kv_commit_check.sv
prep -top kv_commit_check -flatten
memory_map
async2sync
opt -full
techmap
opt -full
check -assert
YS
}

{
    prepare_model "$width"
    # Base and arbitrary-state output refinement. Split only by reference
    # backlog. A value outside 0..5 already violates the capacity relation.
    echo "sat -seq 1 -verify -set rst_ni 0 -prove bad_state 0 -prove bad_ports 0 -show-inputs -show-outputs"
    for n in 0 1 2 3 4 5; do
        echo "sat -seq 1 -verify -set bad_state 0 -set level $n -prove bad_ports 0 -show-inputs -show-outputs"
        # Arbitrary transition, including a repeated or subsequent reset.
        # Constrain only the old state and prove the relation in the new one.
        echo "sat -seq 2 -verify -set-at 1 bad_state 0 -set-at 1 level $n -prove-skip 1 -prove bad_state 0 -show-inputs -show-outputs"
    done
} >"$out/induction.ys"

{
    prepare_model 3
    # No invariant hypothesis. Permit reset at every subsequent sample.
    echo "sat -tempinduct-baseonly -maxsteps 24 -verify -set-at 1 rst_ni 0 -prove bad_state 0 -prove bad_ports 0 -show-inputs -show-outputs"
    # Consecutive accepted bypasses at II=1, then a simultaneous new
    # request, nonempty dequeue and different incoming return.
    echo "sat -seq 8 -set rst_ni 1 -set-at 1 rst_ni 0 -set-at 6 bypass 1 -set-at 7 bypass 1 -set-at 8 bypass 1 -show-inputs -show-outputs"
    echo "sat -seq 8 -set rst_ni 1 -set-at 1 rst_ni 0 -set-at 7 replace_head 1 -show-inputs -show-outputs"
    # Fill all five slots with distinct values. The first return is at
    # step 6. Demand twelve consecutive full/blocked cycles, then read
    # the five original words in order and check the quiescent interface.
    trace="sat -seq 28 -set rst_ni 1 -set-at 1 rst_ni 0"
    for n in 1 2 3 4 5; do
        trace+=" -set-at $((n+1)) accept 1 -set-at $((n+5)) payload_i $n"
        trace+=" -set-at $((n+22)) commit 1 -set-at $((n+22)) data $n"
    done
    for n in {11..22}; do trace+=" -set-at $n full_wait 1"; done
    echo "$trace -set-at 28 idle 1 -show-inputs -show-outputs"
    # Reset with both a stalled head and younger in-flight work. Accept
    # again on release and observe its first legitimate four-cycle return.
    echo "sat -seq 13 -set rst_ni 1 -set-at 1 rst_ni 0 -set-at 7 mixed_busy 1 -set-at 7 grant_i 0 -set-at 8 rst_ni 0 -set-at 9 idle 1 -set-at 13 bypass 1 -show-inputs -show-outputs"
} >"$out/bounded.ys"

sha256sum rtl/groq_kv_commit.sv formal/kv_commit_check.sv \
    synth/dc_fm_openroad/prove_kv_commit.sh "$out/induction.ys" "$out/bounded.ys" >"$out/inputs.sha256"
{
    hostname
    date -u
    echo "PID $$ CPUs $OR_CPUS KV_WIDTH=$width"
    taskset -c "$OR_CPUS" yosys -V
} >"$out/host.log"
for job in induction bounded; do
    taskset -c "$OR_CPUS" yosys -m slang -s "$out/$job.ys" >"$out/$job.log" 2>&1
done
test "$(grep -c '^SAT proof finished - no model found: SUCCESS' "$out/induction.log")" = 13
grep -Fxq 'Reached maximum number of time steps -> proved base case for 24 steps: SUCCESS!' "$out/bounded.log"
test "$(grep -c '^Base case for induction length .* proven\.$' "$out/bounded.log")" = 24
test "$(grep -c '^SAT solving finished - model found:' "$out/bounded.log")" = 4
sha256sum --quiet -c "$out/inputs.sha256"
echo "KV_COMMIT_PASS induction_width=$width induction_queries=13 bmc_width=3 bmc_depth=24 witnesses=4" | tee "$out/result"
