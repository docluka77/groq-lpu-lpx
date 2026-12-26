#!/usr/bin/env bash
# Pin the comparison to the pre-decode revision of the 8x72 FF SRAM.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh SRAM comparison directory}")
flow="$REPO/synth/dc_fm_openroad"
tb="$REPO/uvm_tb/vcs/sram_row_control/write_fourstate.sv"
export SRAM_PROBE_REF=426ed1bb8a3f0270b072d04e73239b7af6b1a842
mkdir "$out"
cd "$out"
mkdir tmp
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
{
    hostname
    date -u
    git -C "$REPO" rev-parse HEAD
    echo "Reference $SRAM_PROBE_REF CPUs $OR_CPUS PID $$"
    taskset -pc $$
    verilator --version
} >host.log
sha256sum "$REPO/sram_ip/groq_sram_macro_sp.sv" "$tb" "$REPO/formal/sram_write_check.sv" \
    "$flow"/{prove_sram_write,run_sram_march_probe,run_sram_march_lec}.sh >inputs.sha256
for width in 3 10; do
    taskset -c "$OR_CPUS" verilator --lint-only -Wall -GADDR_W="$width" \
        --top-module groq_sram_macro_sp "$REPO/sram_ip/groq_sram_macro_sp.sv" >"lint$width.log" 2>&1
done
bash "$flow/prove_sram_write.sh" "$out/proof" | tee proof.log
bash "$flow/prove_sram_march.sh" "$out/legacy" | tee legacy.log
bash "$flow/run_sram_march_probe.sh" "$out/probe" | tee probe.log
grep -Fxq "$SRAM_PROBE_REF" probe/reference.commit
cmp "$out/proof/baseline.sv" "$out/probe/original/groq_sram_macro_sp.sv"
cmp "$out/proof/candidate.sv" "$out/probe/candidate/groq_sram_macro_sp.sv"
for revision in original candidate; do
    mkdir "$revision"
    (
        cd "$revision"
        taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps \
            "$out/probe/$revision/groq_sram_macro_sp.sv" "$tb" \
            -top tb_sram_write_fourstate -o simv >build.log 2>&1
        taskset -c "$OR_CPUS" ./simv >sim.log 2>&1
        grep -x 'SRAM_WRITE_FOURSTATE_PASS cycles=699 reads=618 writes=62 audits=66' sim.log
    )
done
bash "$flow/run_sram_march_lec.sh" "$out/probe" "$out/lec" | tee lec.log
bash "$flow/run_sram_march_depth.sh" "$out/depth" | tee depth.log
sha256sum --quiet -c inputs.sha256
echo SRAM_WRITE_CHECK_COMPLETE
