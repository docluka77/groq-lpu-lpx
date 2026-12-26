#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh IMEM build directory}")
rtl=$(realpath -e "${2:-$REPO/rtl/groq_lpu_imem.sv}")
tb="$REPO/uvm_tb/vcs/imem_fetch/tb.sv"
mkdir "$out"
cd "$out"
sha256sum "$REPO/rtl/groq_pkg.sv" "$rtl" "$tb" >inputs.sha256
flags=()
if ! grep -Eq 'input.*pc_row_i' "$rtl"; then
  flags+=(+define+GROQ_LEGACY_IMEM_PORTS)
fi
taskset -c "$OR_CPUS" vcs -full64 -sverilog "${flags[@]}" -timescale=1ns/1ps "+incdir+$REPO/rtl" "$rtl" "$tb" -top imem_fetch_tb -o simv >build.log 2>&1
taskset -c "$OR_CPUS" ./simv >run.log 2>&1
for depth in 1 7 8 256; do
  grep "^IMEM_CASE_PASS depth=$depth slices=8 " run.log
done
grep -x 'IMEM_FETCH_PASS depths=1,7,8,256' run.log
sha256sum --quiet -c inputs.sha256
