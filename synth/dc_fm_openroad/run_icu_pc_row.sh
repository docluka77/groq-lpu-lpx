#!/usr/bin/env bash
# Standalone 4-state per-slice registered fetch regression.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?new VCS output directory}")
mkdir "$out"
cd "$out"
inputs=("$REPO"/rtl/{groq_icu_slice,groq_lpu_imem}.sv "$REPO/uvm_tb/vcs/pc_row/tb.sv")
sha256sum "$REPO/rtl/groq_pkg.sv" "${inputs[@]}" >inputs.sha256
hostname
date -u
echo "CPU affinity $OR_CPUS"
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "+incdir+$REPO/rtl" \
    "${inputs[@]}" -top pc_row_tb -o simv >build.log 2>&1
taskset -c "$OR_CPUS" ./simv >run.log 2>&1
grep '^PC_ROW_PASS ' run.log
sha256sum --quiet -c inputs.sha256
