#!/usr/bin/env bash
# Combinational lemmas for the 16-lane preselection change.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow=$REPO/synth/dc_fm_openroad
out=$(realpath -m "${1:?fresh output directory}")
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
base=a5fd3c1d23679b5728b1e99b92f8a27234837577
mkdir "$out"
cd "$out"
mkdir tmp
export TMPDIR="$out/tmp" TEMP="$out/tmp" TMP="$out/tmp"
{ hostname; date -u; ps -p $$ -o pid,pgid,lstart; echo "CPUs $OR_CPUS"; yosys -V; } | tee host.log
sha256sum "$REPO/$rtl" "$REPO"/formal/dot_{local,reduction_step}.sv \
  "$flow"/{probe_dot_stage.py,prove_dot_stage.sh} >sources.sha256
git -C "$REPO" show "$base:$rtl" >reference.sv
cp "$REPO/$rtl" candidate.sv
cat >reviewed.sha256 <<'HASHES'
a5b16679f75cb836fa6fa4a593533fa899a23257d51fc1b285c8e62f33b9de56  reference.sv
3f9ddfe6fc8cd40bf6a15d53d1651c8d274df6a6ec283ad808748856cc0d98cb  candidate.sv
HASHES
sha256sum --quiet -c reviewed.sha256
python3 -B "$flow/probe_dot_stage.py"
cat >steps.ys <<YS
read_slang --single-unit --top dot_reduction_step $REPO/formal/dot_reduction_step.sv
prep -top dot_reduction_step -flatten
opt -full
check -assert
sat -verify -prove bad 0
design -reset
read_slang --single-unit -DSYNTHESIS --top dot_local dot_ref.sv dot_impl.sv $REPO/formal/dot_local.sv
prep -top dot_local -flatten
memory_map
opt -full
check -assert
sat -verify -prove flags_bad 0
sat -verify -prove scale_bad 0
YS
for i in {0..15}; do echo "sat -verify -prove lane_bad[$i] 0" >>steps.ys; done
sha256sum *.sv steps.ys sources.sha256 >inputs.sha256
taskset -c "$OR_CPUS" yosys -m slang -s steps.ys >proof.log 2>&1
test "$(grep -c '^SAT proof finished - no model found: SUCCESS' proof.log)" = 19
sha256sum --quiet -c inputs.sha256 sources.sha256 reviewed.sha256
sha256sum proof.log host.log inputs.sha256 >results.sha256
echo "DOT_STAGE_PASS lanes=16 scale=1 flags=1 reduction_step=1 proofs=19"
