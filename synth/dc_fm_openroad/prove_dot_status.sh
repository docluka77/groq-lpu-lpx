#!/usr/bin/env bash
# Full-instance two-state SAT. No arithmetic cuts, mode restrictions or forced
# initialization in the universal checks. Reset is driven for witnesses only.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh DOT status proof directory}")
mkdir "$out"
mkdir "$out/tmp"
export TMPDIR="$out/tmp" TEMP="$out/tmp" TMP="$out/tmp"
cd "$REPO"
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
flow=synth/dc_fm_openroad
{ date -u; hostname; git rev-parse HEAD; echo "CPUs $OR_CPUS PID $$"; yosys -V; } >"$out/host.log"
sha256sum "$rtl" formal/dot_{status,exponents}.sv "$flow/prove_dot_status.sh" "$flow/flow_env.sh" >"$out/source.sha256"
cp "$rtl" "$out/dut.sv"
cp formal/dot_exponents.sv "$out/exponents.sv"
cp formal/dot_status.sv "$out/status.sv"
cd "$out"
# The negative control reinstates the exact incorrect subnormal exponent.
test "$(grep -c "scale_e8_exponent = .*8'd121" dut.sv)" = 1
sed "/scale_e8_exponent = /s/8'd121/8'd120/" dut.sv >mutant.sv
! cmp -s mutant.sv dut.sv || exit 1
cat >proof.ys <<'YS'
read_slang --single-unit -DSYNTHESIS --top dot_exponents dut.sv exponents.sv
prep -top dot_exponents -flatten
async2sync
opt -full
check -assert
sat -verify -timeout 45 -seq 2 -prove-skip 1 -prove bad_exponents 0
design -reset
read_slang --single-unit -DSYNTHESIS --top dot_exponents mutant.sv exponents.sv
prep -top dot_exponents -flatten
async2sync
opt -full
check -assert
sat -falsify -timeout 45 -seq 2 -prove-skip 1 -prove bad_exponents 0 -set rst_n 1 -set valid_i 1 -set mode_i 5 -set act_scale_e8m0_i 1 -set wt_scale_e8m0_i 56 -show bad_exponents
design -reset
read_slang --single-unit -DSYNTHESIS --top dot_status dut.sv status.sv
prep -top dot_status -flatten
async2sync
memory_map
opt -full
check -assert
sat -verify -timeout 45 -seq 3 -prove-skip 2 -prove bad_valid 0
sat -verify -timeout 45 -seq 3 -prove-skip 2 -prove bad_flags 0
sat -verify -timeout 45 -seq 3 -prove-skip 2 -prove bad_result 0
sat -verify -timeout 45 -seq 3 -prove-skip 2 -prove bad_count 0
sat -seq 4 -set rst_n 1 -set-at 1 rst_n 0 -set-at 4 scaled_nan_to_int 1 -show mode_i -show valid_i -show scaled_nan_to_int
sat -seq 4 -set rst_n 1 -set-at 1 rst_n 0 -set-at 4 int_to_scaled_nan 1 -show mode_i -show valid_i -show int_to_scaled_nan
YS
sha256sum dut.sv mutant.sv status.sv exponents.sv proof.ys >inputs.sha256
taskset -c "$OR_CPUS" yosys -m slang -s proof.ys >proof.log 2>&1
test "$(grep -c '^SAT proof finished - no model found: SUCCESS!' proof.log)" = 5
test "$(grep -c '^SAT proof finished - model found: FAIL!' proof.log)" = 1
test "$(grep -c '^SAT solving finished - model found:' proof.log)" = 2
sha256sum --quiet -c inputs.sha256
sha256sum proof.log inputs.sha256 >outputs.sha256
cd "$REPO"
sha256sum --quiet -c "$out/source.sha256"
echo 'DOT_STATUS_PASS universal=5 witnesses=2 negative_controls=1'
