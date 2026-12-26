#!/usr/bin/env bash
# Partition only on control. All 4096 payload bits remain free in every case.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh output directory}")
mkdir "$out"
cd "$REPO"
sha256sum rtl/groq_mxm_zero_select.sv formal/compare_mxm_zero.sv > "$out/inputs.sha256"
{
  echo 'read_slang --single-unit --top compare_mxm_zero rtl/groq_mxm_zero_select.sv formal/compare_mxm_zero.sv'
  echo 'prep -top compare_mxm_zero -flatten'
  echo 'opt -full'
  echo 'sat -verify -set issue_i 0 -prove diff 0'
  for sid in {0..31}; do
    echo "sat -verify -set issue_i 1 -set sid_i $sid -prove diff 0"
  done
} > "$out/prove.ys"
taskset -c "$OR_CPUS" yosys -m slang -s "$out/prove.ys" > "$out/proof.log" 2>&1
test "$(grep -c 'SAT proof finished - no model found: SUCCESS' "$out/proof.log")" = 33
sha256sum -c "$out/inputs.sha256"
echo "MXM_ZERO_PASS idle + 32 SID cases, 16/16 and 3/5 streams"
