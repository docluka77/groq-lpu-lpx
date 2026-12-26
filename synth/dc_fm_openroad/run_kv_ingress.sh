#!/usr/bin/env bash
# Controller and SRAM readback checks against the same RTL file list.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh KV regression directory}")
lanes=${KV_TEST_LANES:-1}
[[ "$lanes" =~ ^(1|2|4)$ ]] || exit 2
mkdir "$out"
cd "$REPO"
mapfile -t paths < <(grep -E '^(rtl|sram_ip)/.*\.sv$' uvm_tb/vcs/chip_commercial/sources.f)
files=("${paths[@]/#/$REPO/}")
flags=("+define+KV_TEST_LANES=$lanes")
if [[ -n ${GROQ_CLAIM_ASAP7_MODEL:-} ]]; then
  files=("$(realpath -e "$GROQ_CLAIM_ASAP7_MODEL")" "${files[@]}")
  flags+=(+define+SYNTH_ASAP7_SRAM)
fi
cd "$out"
hostname
date -u
echo "PID $$ CPUs $OR_CPUS lanes=$lanes"
tb="$REPO/uvm_tb/vcs/mem_claim"
sha256sum "${files[@]}" "$tb"/{kv_ingress,dma_sleep}.sv \
  "$REPO"/rtl/{groq_mem_bank_claim,groq_kv_commit,groq_mxm_zero_select}.sv >inputs.sha256
for test in kv_ingress dma_sleep; do
  mkdir "$out/$test"
  cd "$out/$test"
  taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "+incdir+$REPO/rtl" \
    "+incdir+$REPO/sram_ip" "${flags[@]}" "${files[@]}" "$tb/$test.sv" \
    -top "${test}_tb" -o simv >build.log 2>&1
  taskset -c "$OR_CPUS" ./simv >run.log 2>&1
  if grep -Eq '^(Fatal:|Error-|Error:|Assertion .*failed)' run.log;then exit 1;fi
  if [[ $test == kv_ingress ]];then
    grep -Fx "KV_LANES_PASS lanes=$lanes readbacks=$((lanes*24))" run.log
    grep '^KV_INGRESS_PASS ' run.log
  else
    grep '^DMA_SLEEP_PASS ' run.log
  fi
done
cd "$out"
sha256sum --quiet -c inputs.sha256
