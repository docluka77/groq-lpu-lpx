#!/usr/bin/env bash
# Compose the ICU invariant with a proof on the actual enabled eight-row memory.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh proof directory}")
mkdir "$out"
cd "$REPO"
sha256sum rtl/{groq_pkg,groq_lpu_imem}.sv formal/imem_pc_row_check.sv >"$out/inputs.sha256"
cat >"$out/proof.ys" <<'YS'
read_slang --single-unit --no-implicit-memories -DSYNTHESIS --top imem_pc_row_check -Irtl rtl/groq_pkg.sv rtl/groq_lpu_imem.sv formal/imem_pc_row_check.sv
prep -top imem_pc_row_check -flatten
memory_map
async2sync
opt -full
check -assert
# Unconstrained visible RAM and address, including a same-row write.
sat -verify -seq 1 -prove bad_read 0 -show pc
sat -verify -seq 1 -set rst_n 0 -prove bad_reset 0
# Lower the wide indexed write into Boolean gates. This lets identical
# per-bit enable/data logic merge before importing the two time frames.
techmap
opt -full
abc -g simple
opt -full
check -assert
# Each word after one sampled step must equal its independent next-state spec.
sat -verify -seq 2 -prove-skip 1 -prove bad_write 0 -show wr_en -show wr_slice -show wr_addr
YS
taskset -c "$OR_CPUS" yosys -m slang -s "$out/proof.ys" >"$out/proof.log" 2>&1
test "$(grep -c 'SAT proof finished - no model found: SUCCESS' "$out/proof.log")" = 3
sha256sum --quiet -c "$out/inputs.sha256"
echo 'IMEM_PC_ROW_PASS reads=8 words=64 bits=9216 depth=8'
