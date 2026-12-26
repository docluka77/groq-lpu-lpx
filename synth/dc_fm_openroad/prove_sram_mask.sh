#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh SRAM mask proof directory}")
mkdir "$out"
cd "$out"
rtl="$REPO/sram_ip/groq_sram_macro_sp.sv"
model="$REPO/formal/sram_mask_check.sv"
sha256sum "$rtl" "$model" >inputs.sha256
# One source, two bindings. The preprocessor switch affects only the second.
sed 's/groq_sram_macro_sp/inferred_sram/g' "$rtl" >inferred.sv
printf '%s\n' '`define SYNTH_ASAP7_SRAM' >binding.sv
cat "$rtl" >>binding.sv
for compact in 0 1; do
  cat >"mode$compact.ys" <<YS
read_slang --no-implicit-memories --single-unit -DSYNTHESIS --top sram_mask_check -G COMPACT=$compact inferred.sv binding.sv $model
prep -top sram_mask_check -flatten
memory_map
async2sync
opt -full
techmap
opt -full
opt_clean
sat -verify -seq 1 -prove address_error 0
sat -verify -seq 1 -set rst_n 0 -set array_diff 0 -prove mismatch 0
sat -verify -seq 2 -set-at 1 mismatch 0 -prove-skip 1 -prove mismatch 0
YS
  taskset -c "$OR_CPUS" yosys -m slang -s "mode$compact.ys" >"mode$compact.log" 2>&1
  test "$(grep -c 'SAT proof finished - no model found: SUCCESS' "mode$compact.log")" = 3
  echo "SRAM_MASK_PROVEN compact=$compact address reset preservation"
done
sha256sum --quiet -c inputs.sha256
