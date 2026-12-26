#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh output root}")
mkdir "$out"
rtl="$REPO/sram_ip/groq_sram_macro_sp.sv"
tb="$REPO/uvm_tb/vcs/sram_row_control/depth.sv"
macro="$ASAP7_PDK/verilog/fakeram7_2048x39.v"
sha256sum "$rtl" "$tb" "$macro" >"$out/inputs.sha256"
hostname
date -u
echo "PID $$ CPUs $OR_CPUS"
for flavor in inferred asap7 compact; do
    mkdir "$out/$flavor"
    cd "$out/$flavor"
    flags=()
    if [[ $flavor != inferred ]]; then flags=(+define+SYNTH_ASAP7_SRAM "$macro"); fi
    if [[ $flavor == compact ]]; then flags+=(+define+TEST_COMPACT); fi
    taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "${flags[@]}" \
        "$rtl" "$tb" -top tb_march_depth -o simv >build.log 2>&1
    taskset -c "$OR_CPUS" ./simv >sim.log 2>&1
    echo "$flavor"
    for depth in 1 7 8 256 1024 2048; do
        grep -x "MARCH_DEPTH_PASS rows=$depth completed=2 paused=$((depth*10)) aborted=2" sim.log
    done
    grep -x MARCH_DEPTH_COMPLETE sim.log
done
sha256sum --quiet -c "$out/inputs.sha256"
