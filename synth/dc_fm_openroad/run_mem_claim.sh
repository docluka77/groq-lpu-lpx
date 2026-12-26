#!/usr/bin/env bash
# Four-state arbitration and LPU integration tests in fresh VCS directories.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?new VCS output directory}")
src=$(realpath -e "${2:-$REPO}")
mkdir "$out"
cd "$out"
hostname
date -u
echo "CPU $OR_CPUS"
git -C "$src" rev-parse HEAD
tb=$REPO/uvm_tb/vcs/mem_claim
for suite in claim writes; do
  flags=()
  mkdir "$out/$suite"
  cd "$out/$suite"
  if [[ $suite == claim ]]; then
    top=mem_claim_tb
    inputs=("$REPO/rtl/groq_pkg.sv" "$REPO/rtl/groq_mem_bank_claim.sv" "$REPO/rtl/groq_pcie_c2c_dma.sv" "$tb/tb.sv")
    extra=()
    marker=MEM_CLAIM_PASS
  else
    top=mem_host_writes_tb
    mapfile -t paths < <(sed -n -E '/^(rtl|sram_ip)\//p; /^rtl\/groq_lpu_top.sv$/q' "$src/uvm_tb/vcs/chip_commercial/sources.f")
    inputs=("${paths[@]/#/$src/}" "$tb/lpu_writes.sv")
    extra=("$src/rtl/groq_mxm_zero_select.sv")
    if [[ -n ${GROQ_CLAIM_ASAP7_MODEL:-} ]]; then
      model=$(realpath -e "$GROQ_CLAIM_ASAP7_MODEL")
      inputs=("$model" "${inputs[@]}")
      flags=(+define+SYNTH_ASAP7_SRAM)
    fi
    marker=MEM_HOST_WRITES_PASS
  fi
  sha256sum "${inputs[@]}" "${extra[@]}" >inputs.sha256
  taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "+incdir+$src/rtl" \
    "+incdir+$src/sram_ip" "${flags[@]}" "${inputs[@]}" -top "$top" -o simv >build.log 2>&1
  taskset -c "$OR_CPUS" ./simv >run.log 2>&1
  grep "^$marker " run.log
  sha256sum --quiet -c inputs.sha256
done
