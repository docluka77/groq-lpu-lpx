#!/usr/bin/env bash
# Two exact comparisons against 6616bd0. Restrict the arithmetic proof
# to one 16-row column and one register boundary with arbitrary operands.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh output directory}")
mkdir "$out"
cd "$out"
ref=6616bd0db204ac87ff0b7ae79d4e890190f7bd1f
ln -s "$REPO/rtl" rtl
git -C "$REPO" show "$ref:rtl/groq_mxm_slice.sv" |
  sed -e 's/groq_mxm_/base_mxm_/g' -e 's/GROQ_MXM_SLICE_SV/BASE_MXM_SLICE_SV/g' > base_mxm_slice.sv
git -C "$REPO" show "$ref:rtl/groq_icu_slice.sv" |
  sed 's/groq_icu_slice/base_icu_slice/g' > base_icu_slice.sv
cat > compare_column.sv <<'SV'
module compare_column(input logic clk, input logic [127:0] a, w, output logic diff);
  logic signed [19:0] old_sum, old_q, current_sum;
  base_mxm_col_int8 original (.act_i(a), .wt_i(w), .delta_o(old_sum));
  always_ff @(posedge clk) old_q <= old_sum;
  groq_mxm_col_int8 current (.clk(clk), .act_i(a), .wt_i(w), .delta_o(current_sum));
  assign diff = old_q != current_sum;
endmodule
SV
cat > column.ys <<'YS'
read_slang --single-unit --top compare_column -Irtl rtl/groq_pkg.sv rtl/groq_mxm_slice.sv base_mxm_slice.sv compare_column.sv
prep -top compare_column -flatten
memory_map
opt_clean
opt -full
sat -verify -seq 2 -prove-skip 1 -prove diff 0
YS
cat > icu.ys <<'YS'
read_slang --single-unit --top base_icu_slice -Irtl rtl/groq_pkg.sv base_icu_slice.sv
prep -top base_icu_slice -flatten
memory_map
opt_clean
design -stash ref
read_slang --single-unit --top groq_icu_slice -Irtl rtl/groq_pkg.sv rtl/groq_icu_slice.sv
prep -top groq_icu_slice -flatten
memory_map
opt_clean
# The 6616bd0 reference has no row sideband. Compare all its outputs in
# both modes. The extra 64 pins are checked by prove_icu_pc_row.sh.
select -assert-count 1 groq_icu_slice/w:pc_row_o
delete -output groq_icu_slice/w:pc_row_o
opt_clean
check -assert
design -copy-from ref base_icu_slice
equiv_make base_icu_slice groq_icu_slice equiv
hierarchy -top equiv
async2sync
opt_clean
equiv_simple
equiv_induct -seq 3
equiv_status -assert
YS
sed 's/--top groq_icu_slice -Irtl/--top groq_icu_slice -G P_PC_ROW=1 -Irtl/' icu.ys >icu_row.ys
grep -q -- '-G P_PC_ROW=1' icu_row.ys
for i in column icu icu_row; do
  taskset -c "$OR_CPUS" yosys -m slang -s "$i.ys" > "$i.log" 2>&1
done
grep 'SAT proof finished - no model found: SUCCESS' column.log
grep 'Equivalence successfully proven' icu.log
grep 'Equivalence successfully proven' icu_row.log
