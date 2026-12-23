#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh output directory}")
mkdir "$out"
cd "$out"
ref=6616bd0db204ac87ff0b7ae79d4e890190f7bd1f
git -C "$REPO" show "$ref:rtl/groq_mxm_slice.sv" |
  sed -e 's/groq_mxm_/base_mxm_/g' -e 's/GROQ_MXM_SLICE_SV/BASE_MXM_SLICE_SV/g' > base_mxm_slice.sv
files=("$REPO/rtl/groq_mxm_slice.sv" base_mxm_slice.sv "$REPO/formal/tb_mxm_retime.sv")
sha256sum "$REPO/rtl/groq_pkg.sv" "${files[@]}" > inputs.sha256
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "+incdir+$REPO/rtl" \
  "${files[@]}" -top tb_mxm_retime -o simv > compile.log 2>&1
for seed in 6616 9506 20261223; do
  taskset -c "$OR_CPUS" ./simv "+ntb_random_seed=$seed" > "$seed.log" 2>&1
  grep '^MXM_RETIME_PASS' "$seed.log"
done
sha256sum -c inputs.sha256
