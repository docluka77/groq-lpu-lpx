#!/usr/bin/env bash
# Prove equality from reset and preservation from every matching state.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh SRAM proof directory}")
mkdir "$out"
cd "$out"
ref=164467dd8c56d53d5c665841adfaaf8c1544f906
rtl=sram_ip/groq_sram_macro_sp.sv
git -C "$REPO" show "$ref:$rtl" | sed 's/groq_sram_macro_sp/base_sram_macro_sp/g' >original.sv
cp "$REPO/$rtl" candidate.sv
cp "$REPO/formal/sram_row_check.sv" .
sha256sum original.sv candidate.sv sram_row_check.sv >inputs.sha256
cat >proof.ys <<'YS'
read_slang --no-implicit-memories --single-unit -DSYNTHESIS --top sram_row_check original.sv candidate.sv sram_row_check.sv
prep -top sram_row_check -flatten
memory_map
async2sync
opt -full
techmap
opt -full
opt_clean
# Reset must agree for any common, uninitialized memory image.
sat -verify -seq 1 -set rst_n 0 -set array_diff 0 -prove mismatch 0
# Prove preservation from any matching state, including reset and wake-up.
sat -verify -seq 2 -set-at 1 mismatch 0 -prove-skip 1 -prove mismatch 0
# Also prove exact legacy behavior, including sticky fail, away from the
# changed case. Only this supplemental check excludes a pending-read clamp.
sat -verify -seq 1 -set rst_n 0 -set array_diff 0 -prove legacy_mismatch 0
sat -verify -seq 2 -set-at 1 legacy_mismatch 0 -set-at 1 capture 0 -prove-skip 1 -prove legacy_mismatch 0
YS
taskset -c "$OR_CPUS" yosys -m slang -s proof.ys >proof.log 2>&1
test "$(grep -c 'SAT proof finished - no model found: SUCCESS' proof.log)" = 4
cmp candidate.sv "$REPO/$rtl"
sha256sum --quiet -c inputs.sha256
echo 'SRAM_MARCH_PASS full-word reference plus uninterrupted legacy equivalence'
