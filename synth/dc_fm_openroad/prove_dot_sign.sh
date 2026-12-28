#!/usr/bin/env bash
# Prove the alias separately from register matching. Preserve nonzero witnesses.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh proof directory}")
mkdir "$out"
cd "$out"
mkdir scratch
export TMPDIR="$out/scratch" TMP="$out/scratch" TEMP="$out/scratch"
cp "$REPO/rtl/groq_mxfp8_nvfp4_dot_engine.sv" dut.sv
cp "$REPO/formal/dot_sign_extend.sv" .
{ hostname; date -u; echo "$OR_CPUS"; yosys -V; } >host.log
cat >sign.ys <<'YS'
read_slang --single-unit -DSYNTHESIS --top dot_sign_extend dut.sv dot_sign_extend.sv
prep -top dot_sign_extend -flatten
async2sync
opt -full
check -assert
sat -verify -seq 1 -prove bad_d 0
sat -verify -seq 2 -prove-skip 1 -prove bad_q 0
sat -seq 2 -set-at 2 negative 1 -show-inputs
sat -seq 2 -set-at 2 positive 1 -show-inputs
YS
sha256sum dut.sv dot_sign_extend.sv sign.ys "$REPO/synth/dc_fm_openroad/prove_dot_sign.sh" >inputs.sha256
taskset -c "$OR_CPUS" yosys -m slang -s sign.ys >proof.log 2>&1
test "$(grep -c '^SAT proof finished - no model found: SUCCESS!' proof.log)" -eq 2
test "$(grep -c '^SAT solving finished - model found:' proof.log)" -eq 2
sha256sum --quiet -c inputs.sha256
sha256sum host.log inputs.sha256 proof.log >results.sha256
echo DOT_SIGN_ALIAS_PASS
