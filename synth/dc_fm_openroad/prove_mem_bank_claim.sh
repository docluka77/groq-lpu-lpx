#!/usr/bin/env bash
# Compare one MEM-side reservation block, not the DMA/KV arbitration policy.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh MEM bank claim proof directory}")
mkdir "$out"
mkdir "$out/tmp" "$out/vcs"
cd "$REPO"
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
files=(rtl/groq_pkg.sv rtl/groq_mem_bank_claim.sv formal/mem_bank_claim_check.sv)
cat >"$out/proof.ys" <<'YS'
read_slang --single-unit -DSYNTHESIS --top mem_bank_claim_check rtl/groq_pkg.sv rtl/groq_mem_bank_claim.sv formal/mem_bank_claim_check.sv
prep -top mem_bank_claim_check -flatten
opt -full
check -assert
sat -verify -prove bad_history 0 -show-inputs -show-outputs
sat -verify -prove bad_rules 0 -show-inputs -show-outputs
YS
sha256sum "${files[@]}" synth/dc_fm_openroad/prove_mem_bank_claim.sh "$out/proof.ys" >"$out/inputs.sha256"
{
    hostname
    date -u
    echo "PID $$ CPUs $OR_CPUS"
    echo "Historical equations from 0e4bb3b5fe67f8ecb9b0548486cb5593a80fdf63"
    taskset -c "$OR_CPUS" yosys -V
} >"$out/host.log"
taskset -c "$OR_CPUS" yosys -m slang -s "$out/proof.ys" >"$out/proof.log" 2>&1
test "$(grep -c '^SAT proof finished - no model found: SUCCESS' "$out/proof.log")" = 2
(
    cd "$out/vcs"
    taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps +define+MEM_BANK_CLAIM_VCS \
        "${files[@]/#/$REPO/}" -top mem_bank_claim_tb -o simv >build.log 2>&1
    taskset -c "$OR_CPUS" ./simv >run.log 2>&1
    grep -Fx 'MEM_BANK_CLAIM_VCS_PASS banks=3,4 checks=278534' run.log
)
sha256sum --quiet -c "$out/inputs.sha256"
echo 'MEM_BANK_CLAIM_PASS sat=2 banks=2,4,8 aw=3,10 vcs=278534' | tee "$out/result"
